import SwiftUI

@MainActor struct ManagerTransferMarketView: View {
    let world: ManagerWorld
    let perform: (ManagerTransferCommand) throws -> Void
    @State private var page = "선수 탐색"
    @State private var league = "domestic-first"
    @State private var team = ""
    @State private var position = "전체"
    @State private var editor: Editor?
    @State private var error: String?
    @State private var pending: ManagerTransferCommand?
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Editor: Identifiable {
        enum Mode { case buy, sale, counter, finalize(UUID), register(UUID) }
        let id = UUID()
        let player: ManagerWorldPlayer
        let terms: ManagerTransferTerms
        let mode: Mode
    }

    private let panel = ManagerInfoPalette.panel
    private let gold = ManagerInfoPalette.gold
    private var own: String { world.controlledClubID }
    private var open: Bool { ManagerTransferRules.isOpen(world) && world.play?.activeMatch == nil && world.finances != nil }
    private var japanSelected: Bool { league == ManagerJapanMarket.leagueID }
    private var balance: ManagerTransferBalance? { try? ManagerTransferRules.balance(in: world, team: own) }
    private func name(_ team: String) -> String { ClubIdentity.resolve(teamID: team)?.name ?? team }
    private func won(_ amount: Int) -> String { amount.formatted(.number.locale(Locale(identifier: "ko_KR"))) + "원" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(open ? "이적시장 열림" : "이적시장 조회 전용").managementFont(.sectionTitle)
                    .foregroundStyle(open ? Color(hex: 0x97d8bb) : ManagerInfoPalette.muted)
                    .accessibilityIdentifier("managerTransferStatus")
                Text("6월 25일~7월 5일 · 15라운드 공식 정산 후").managementFont(.label)
                if !open {
                    detail("경기 중이거나 창구가 닫혀 있으면 제안과 확정을 할 수 없습니다. 원장이 없는 구단은 먼저 날짜를 진행해 주세요.")
                }
                if let balance { amount("지금 쓸 수 있는 금액", balance.available) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(panel)
            tabBar
            if let error { detail(error).accessibilityIdentifier("managerTransferError") }
            if page == "선수 탐색" { scouting }
            else if page == "오퍼함" { inbox }
            else { reserves }
        }.sheet(item: $editor) { item in
            ManagerTransferContractView(world: world, editor: context(item), perform: submit)
        }
    }

    private var tabBar: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            ForEach(["선수 탐색","오퍼함","예비 명단"], id: \.self) { tab in
                Button(tab) { page = tab; error = nil }
                    .buttonStyle(ManagementButtonStyle(variant: page == tab ? .primary : .secondary, compact: true))
                    .accessibilityAddTraits(page == tab ? [.isSelected] : [])
                    .accessibilityIdentifier(tab == "선수 탐색" ? "managerTransferBrowse" : tab == "오퍼함" ? "managerTransferInbox" : "managerTransferReserves")
            }
        }
    }

    private var scouting: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("리그 · 상대 구단").managementFont(.sectionTitle).foregroundStyle(gold)
            Picker("리그", selection: Binding(get: { league }, set: { value in
                league = value; team = ""
            })) {
                Text("국내 1군").tag("domestic-first")
                Text("일본 1군").tag(ManagerJapanMarket.leagueID)
            }.pickerStyle(.menu).accessibilityIdentifier("managerTransferLeague")
            let teams = japanSelected ? ManagerJapanMarket.teamIDs : world.rules.teamIDs.filter { $0 != own }
            Picker("구단", selection: $team) {
                Text("모든 타 구단").tag("")
                ForEach(teams, id: \.self) { Text(name($0)).tag($0) }
            }.pickerStyle(.menu).accessibilityIdentifier("managerTransferTeam")
            Picker("포지션", selection: $position) {
                ForEach(["전체","투수","야수"], id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.menu).accessibilityIdentifier("managerTransferPosition")
            let source = japanSelected ? teams.filter { team.isEmpty || $0 == team }.flatMap {
                ManagerJapanMarket.roster($0, in: world)
            } : world.marketPlayers(world.players)
            let players = source.filter {
                $0.teamID != own && (team.isEmpty || $0.teamID == team) &&
                    (position == "전체" || (position == "투수" ? $0.role == .pitcher : $0.role == .batter))
            }
            if players.isEmpty { detail("선택 조건에 맞는 선수가 없습니다.") }
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(players) { p in
                    let initial = ManagerTransferRules.conditions(for: p, in: world, buyer: own)
                    Button {
                        editor = .init(player:p,terms:initial,mode:.buy)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            ManagerInfoPlayerIdentity(player: p, gameDate: world.gameDate)
                            detail(ManagerJapanMarket.isJapanese(p.teamID) ? "일본 1군 · " + name(p.teamID) : name(p.teamID))
                            amount("협상 기준 이적료",initial.fee)
                        }.padding(10).background(panel).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("managerTransferCandidate-" + p.id.uuidString)
                }
            }
            if japanSelected {
                detail("일본 1군에서만 영입 · 양쪽 창구 개방 시 제안 · 해당 시즌 말까지 계약")
                if !ManagerJapanMarket.isOpen(in: world, on: world.gameDate) {
                    detail("일본 창구가 닫혀 있습니다. 선수와 계약 조건은 열람할 수 있습니다.")
                        .accessibilityIdentifier("managerTransferJapanWindow")
                }
            }
        }
    }

    private var inbox: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("받은 제안").managementFont(.sectionTitle).foregroundStyle(gold)
            let incoming = ManagerTransferRules.incoming(in: world)
            if incoming.isEmpty { detail("현재 확인할 매입 요청이 없습니다.") }
            ForEach(incoming, id: \.playerID) { terms in
                if let player = world.ownedRoster(own).first(where: { $0.id == terms.playerID }) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(player.name + " · " + name(terms.buyerID)).managementFont(.label)
                        amount("받을 이적료", terms.fee)
                        Button("판매 제안 검토") { editor = .init(player:player,terms:terms,mode:.sale) }
                            .buttonStyle(ManagementButtonStyle(compact:true)).disabled(!open)
                            .accessibilityIdentifier("managerTransferReviewSale")
                        Button("역제안") { editor = .init(player:player,terms:terms,mode:.counter) }
                            .buttonStyle(ManagementButtonStyle(variant:.secondary,compact:true)).disabled(!open)
                    }.padding(10).background(panel)
                }
            }
            Text("보낸 제안").managementFont(.sectionTitle).foregroundStyle(gold)
            let offers = ManagerTransferRules.openOffers(in:world)
            if offers.isEmpty { detail("심사 중이거나 확정할 제안이 없습니다.") }
            ForEach(offers) { entry in
                if case let .offer(terms) = entry.command.action,
                   let p = world.playerOfferedBy(terms.playerID, team: terms.sellerID) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(p.name + " · " + name(terms.buyerID)).managementFont(.label)
                        if ManagerJapanMarket.isJapanese(terms.sellerID) { internationalRoute(terms) }
                        detail(entry.command.date == world.gameDate ? "다음 날짜 심사 대기" : "조건 재검토 가능")
                        amount("이적료",terms.fee)
                        if let year = terms.guaranteeThroughYear { detail("\(year)년 말까지 · 고정 주급 \(terms.weekly.formatted())원") }
                        Button("확정 조건 검토") { editor = .init(player:p,terms:terms,mode:.finalize(entry.id)) }
                            .buttonStyle(ManagementButtonStyle(compact:true))
                            .disabled(!open || entry.command.date == world.gameDate || p.teamID != terms.sellerID)
                            .accessibilityIdentifier("managerTransferReviewFinalize")
                        Button("제안 회수") { _ = submit(.withdraw(entry.id)) }
                            .buttonStyle(ManagementButtonStyle(variant:.secondary,compact:true)).disabled(!open)
                    }.padding(10).background(panel)
                }
            }
            Text("확정 거래").managementFont(.sectionTitle).foregroundStyle(gold)
            ForEach((world.market?.deals ?? []).reversed()) { entry in
                if let terms = entry.deal {
                    let playerName = world.players.first { $0.id == terms.playerID }?.name ?? "선수"
                    VStack(alignment: .leading, spacing: 4) {
                        Text(playerName + (terms.buyerID == own ? " 영입" : " 판매")).managementFont(.label)
                        if ManagerJapanMarket.isJapanese(terms.sellerID) {
                            detail(entry.command.date); internationalRoute(terms)
                        } else {
                            detail(entry.command.date + " · " + name(terms.sellerID) + " → " + name(terms.buyerID))
                        }
                        amount("확정 이적료",terms.fee)
                        if let year = terms.guaranteeThroughYear { detail("\(year)년 말까지 · 고정 주급 \(terms.weekly.formatted())원") }
                    }.padding(10).background(panel).accessibilityIdentifier("managerTransferCompleted")
                }
            }
        }
    }

    private func internationalRoute(_ terms: ManagerTransferTerms) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 7))
        return layout {
            ForEach([terms.sellerID, terms.buyerID], id: \.self) { id in
                HStack(spacing: 4) {
                    if let club = ClubIdentity.resolve(teamID: id) {
                        Image(club.asset).resizable().interpolation(.none).scaledToFit()
                            .frame(width: 22, height: 22).accessibilityHidden(true)
                    }
                    detail((id == terms.sellerID ? "일본 1군 · " : "국내 1군 · ") + name(id))
                }
            }
        }.accessibilityElement(children: .combine).accessibilityIdentifier("managerTransferInternationalRoute")
    }

    private var reserves: some View {
        let active = Set(world.roster(own).map(\.id))
        let players = world.ownedRoster(own).filter { !active.contains($0.id) }
        return VStack(alignment: .leading, spacing: 8) {
            detail("경기 등록 \(active.count)/26 · 예비 선수의 소속·계약·급여는 그대로 유지됩니다.")
            if players.isEmpty { detail("예비 명단이 비어 있습니다.") }
            ForEach(players) { p in
                Button {
                    editor = .init(player:p,terms:ManagerTransferRules.conditions(for:p,in:world,buyer:own),mode:.register(p.id))
                } label: {
                    ManagerInfoPlayerIdentity(player:p,gameDate:world.gameDate)
                        .padding(10).background(panel).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!open)
            }
        }
    }

    private func submit(_ action: ManagerTransferAction) -> String? {
        let command: ManagerTransferCommand
        if let pending, pending.revision == world.revision, pending.action == action { command = pending }
        else { command = .init(id: UUID(),revision:world.revision,date:world.gameDate,action:action) }
        pending = command
        do { try perform(command); pending = nil; error = nil; editor = nil; page = "오퍼함"; return nil }
        catch { self.error = error.localizedDescription; return error.localizedDescription }
    }

    private func context(_ editor: Editor) -> ManagerTransferContractView.Context {
        let mode: ManagerTransferContractView.Mode
        switch editor.mode {
        case .buy: mode = .buy
        case .sale: mode = .sale
        case .counter: mode = .counter
        case let .finalize(id): mode = .finalize(id)
        case let .register(id): mode = .register(id)
        }
        return .init(player:editor.player, terms:editor.terms, mode:mode)
    }

    private func detail(_ text: String) -> some View {
        Text(text).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted).fixedSize(horizontal:false,vertical:true)
    }
    private func amount(_ label: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            detail(label)
            Text(won(value)).managementFont(.label).monospacedDigit().foregroundStyle(gold)
        }.frame(maxWidth: .infinity,alignment:.leading)
    }
}

@MainActor private struct ManagerTransferContractView: View {
    enum Mode { case buy, sale, counter, finalize(UUID), register(UUID) }
    struct Context {
        let player: ManagerWorldPlayer
        let terms: ManagerTransferTerms
        let mode: Mode
    }
    let world: ManagerWorld
    let editor: Context
    let perform: (ManagerTransferAction) -> String?
    @State private var fee: String
    @State private var weekly: String
    @State private var role: ManagerTransferRole
    @State private var reserve: UUID?
    @State private var length = ManagerTransferQuoteLength.current
    @State private var reviewing = false
    @State private var confirmingOffer = false
    @State private var error: String?
    @AccessibilityFocusState private var confirmationTitleFocused: Bool
    @AccessibilityFocusState private var reviewButtonFocused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    private let gold = ManagerInfoPalette.gold
    private let mint = Color(hex: 0xa5dfc5)
    private let expense = Color(hex: 0xffc1a3)
    private var forReview: Bool { reviewing || !editing }
    private var japan: Bool { ManagerJapanMarket.isJapanese(editor.terms.sellerID) }
    private var canChoosePeriod: Bool { if case .buy = editor.mode { !japan } else { false } }
    private var futureQuoteOnly: Bool {
        canChoosePeriod && length != .current && (world.seasonYear != 2027 || length != .twoSeasons
            || ManagerTransferRules.futureLimit(in: world, team: world.controlledClubID) == nil)
    }
    private var reviewedOfferID: UUID? {
        if case let .finalize(id) = editor.mode { return id }
        return nil
    }
    private var missingCurrentBudget: Bool {
        (canChoosePeriod || japan) && world.finances?.account(for: world.controlledClubID) == nil
    }
    private var endOfContract: String {
        "\(canChoosePeriod ? length.endYear(from: world.seasonYear) : editor.terms.guaranteeThroughYear ?? world.seasonYear)년 12월 31일"
    }
    private var marketAllowsAction: Bool {
        ManagerTransferRules.allows(editor.terms, in: world) && world.play?.activeMatch == nil
    }

    private var offerBudgetIssue: String? {
        guard forReview, editing || reviewedOfferID != nil, marketAllowsAction,
              !futureQuoteOnly, !missingCurrentBudget, let terms else { return nil }
        do {
            try ManagerTransferRules.requireBudget(terms, in: world, ignoring: reviewedOfferID)
            return nil
        } catch ManagerTransferError.insufficient {
            if let balance = try? ManagerTransferRules.balance(in: world, team: terms.buyerID, ignoring: reviewedOfferID),
               let wages = try? ManagerTransferRules.weeklyCommitment(terms.weekly, from: world.gameDate, seasonYear: world.seasonYear),
               wages > balance.payrollLimit - balance.committed - balance.heldPayroll {
                return "\(world.seasonYear)년 급여 한도가 부족합니다."
            }
            return "이적료와 올해 급여를 예약할 가용 예산이 부족합니다."
        } catch {
            return error.localizedDescription
        }
    }

    private var submissionBlocked: Bool {
        !marketAllowsAction || futureQuoteOnly || missingCurrentBudget || (editableRoster && reserve == nil)
            || terms == nil || offerBudgetIssue != nil
    }
    init(world: ManagerWorld, editor: Context, perform: @escaping (ManagerTransferAction) -> String?) {
        self.world = world; self.editor = editor; self.perform = perform
        _fee = State(initialValue: String(editor.terms.fee / 10_000))
        _weekly = State(initialValue: String(editor.terms.weekly / 10_000))
        _role = State(initialValue: editor.terms.role)
        _reserve = State(initialValue: editor.terms.buyerReserveID)
    }

    private var editing: Bool { switch editor.mode { case .buy,.counter: true; default:false } }
    private var registering: Bool { if case .register = editor.mode { true } else { false } }
    private var outgoing: Bool { editor.terms.sellerID == world.controlledClubID && !registering }
    private var editableRoster: Bool { !outgoing && world.roster(world.controlledClubID).count >= 26 }
    private var terms: ManagerTransferTerms? {
        if editing {
            guard let f = Int(fee), let w = Int(weekly), (0...200_000).contains(f), (1...3_000).contains(w) else { return nil }
            return .init(playerID:editor.terms.playerID,buyerID:editor.terms.buyerID,sellerID:editor.terms.sellerID,
                         fee:f*10_000,weekly:w*10_000,role:role,buyerReserveID:reserve,
                         guaranteeThroughYear: canChoosePeriod && length == .twoSeasons && world.seasonYear == 2027 ? 2028 : nil)
        }
        var copy = editor.terms
        copy.buyerReserveID = reserve
        return copy
    }
    private func won(_ value: Int) -> String { value.formatted() + "원" }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            playerCard.id("contract-top")
                            if registering {
                                caption("경기 등록만 바뀝니다. 계약과 급여는 그대로 유지됩니다.")
                            } else if forReview, let terms {
                                receipt(terms)
                            } else {
                                negotiation
                            }
                            if editableRoster { rosterSelection }
                        }.padding(.horizontal, 16).padding(.vertical, 12)
                            .frame(maxWidth: 560).frame(maxWidth: .infinity)
                    }.accessibilityIdentifier("managerTransferContractScroll")
                        .onChange(of: reviewing) { _, _ in scroll.scrollTo("contract-top", anchor: .top) }
                }
                actions
            }.background(ManagerInfoPalette.canvas.ignoresSafeArea())
                .disabled(confirmingOffer)
                .accessibilityHidden(confirmingOffer)
                .navigationTitle(registering ? "경기 등록" : forReview ? "계약 계산서" : "선수 계약")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("닫기") { dismiss() }
                            .disabled(confirmingOffer)
                            .accessibilityHidden(confirmingOffer)
                    }
                }
        }
        .allowsHitTesting(!confirmingOffer)
        .accessibilityHidden(confirmingOffer)
        .overlay {
            if confirmingOffer, let terms { offerConfirmation(terms) }
        }
        .interactiveDismissDisabled(confirmingOffer)
        .preferredColorScheme(.dark).foregroundStyle(ManagerInfoPalette.ink).tint(gold)
    }

    private var playerCard: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return VStack(alignment: .leading, spacing: 10) {
            layout {
                ManagerRosterPortrait(player: editor.player, size: 74)
                    .overlay(Rectangle().strokeBorder(gold.opacity(0.7)).allowsHitTesting(false))
                VStack(alignment: .leading, spacing: 4) {
                    Text(registering ? "예비 명단" : outgoing ? "판매 검토" : "영입 검토")
                        .managementFont(.helper).foregroundStyle(gold)
                    Text(editor.player.name).managementFont(.sectionTitle)
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerTransferContractPlayer")
                    caption("#\(editor.player.number) · " + ManagerInfoDisplay.position(editor.player)
                        + " · " + ManagerInfoDisplay.age(editor.player, on: world.gameDate))
                }.fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !registering {
                Divider().overlay(gold.opacity(0.35))
                clubRoute
            }
        }.padding(12)
            .background {
                GeometryReader { proxy in
                    Image("ManagerLockerroom").resizable().interpolation(.none).scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height).clipped()
                        .overlay(ManagerInfoPalette.canvas.opacity(0.82))
                }.accessibilityHidden(true)
            }
            .overlay(Rectangle().strokeBorder(gold.opacity(0.52)).allowsHitTesting(false))
    }

    private var clubRoute: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 8))
        return layout {
            club(editor.terms.sellerID, caption: "현재 소속")
            if !typeSize.isAccessibilitySize {
                Image(systemName: "arrow.right").foregroundStyle(gold).accessibilityHidden(true)
            }
            club(editor.terms.buyerID, caption: "영입 구단")
        }
    }

    private func club(_ id: String, caption label: String) -> some View {
        let club = ClubIdentity.resolve(teamID: id)
        return HStack(spacing: 6) {
            if let club {
                Image(club.asset).resizable().interpolation(.none).scaledToFit()
                    .frame(width: 28, height: 28).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                caption(japan ? label + " · " + (ManagerJapanMarket.isJapanese(id) ? "일본 1군" : "국내 1군") : label)
                Text(club?.name ?? id).managementFont(.label).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var negotiation: some View {
        VStack(alignment: .leading, spacing: 9) {
            heading("제안 조건")
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 9))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            layout {
                field("이적료", value: $fee)
                field("주급", value: $weekly)
            }
            if canChoosePeriod { periodSelection }
            else { detailLine("계약 종료", endOfContract) }
            Picker("계약 역할", selection: $role) {
                ForEach(ManagerTransferRole.choices(for: editor.player), id: \.self) {
                    Text($0.rawValue).tag($0)
                }
            }.pickerStyle(.menu).frame(minHeight: 44)
        }.padding(12).background(ManagerInfoPalette.panel)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule).allowsHitTesting(false))
    }

    private var periodSelection: some View {
        VStack(alignment: .leading, spacing: 6) {
            caption("계약 기간 · 같은 주급")
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 6))
                : AnyLayout(HStackLayout(spacing: 6))
            layout {
                ForEach(ManagerTransferQuoteLength.allCases, id: \.rawValue) { option in
                    let year = option.endYear(from: world.seasonYear)
                    Button {
                        length = option
                        error = nil
                    } label: {
                        Text(verbatim: "\(year)년 말")
                    }.buttonStyle(ManagementButtonStyle(variant: .secondary, selected: length == option, compact: true))
                        .accessibilityAddTraits(length == option ? [.isSelected] : [])
                        .accessibilityIdentifier("managerTransferTerm-\(option.rawValue)")
                }
            }
        }
    }

    private var rosterSelection: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("경기 등록 조정")
            Picker("등록 제외할 선수", selection: $reserve) {
                Text("등록 제외 선수 선택").tag(UUID?.none)
                ForEach(world.roster(world.controlledClubID)) {
                    Text($0.name + " · #" + String($0.number)).tag(Optional($0.id))
                }
            }.pickerStyle(.menu).frame(minHeight: 44)
                .accessibilityIdentifier("managerTransferReservePicker")
            caption("제외된 선수는 예비 명단으로 이동합니다. 계약과 급여는 유지됩니다.")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(ManagerInfoPalette.panel)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule).allowsHitTesting(false))
    }

    private var actions: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 6))
            : AnyLayout(HStackLayout(spacing: 7))
        return VStack(alignment: .leading, spacing: 7) {
            if let error {
                caption(error).foregroundStyle(expense).accessibilityIdentifier("managerTransferContractError")
            }
            if forReview && futureQuoteOnly {
                caption("예산 미확정 · 견적 전용")
                    .accessibilityIdentifier("managerTransferContractAvailability")
            } else if forReview && marketAllowsAction && missingCurrentBudget {
                caption("구단 재정 원장 미확정 · 견적 전용")
                    .accessibilityIdentifier("managerTransferContractAvailability")
            } else if forReview && !marketAllowsAction && !registering {
                caption(world.play?.activeMatch == nil ? "이적시장 닫힘 · 계산서만 열람할 수 있습니다." : "경기 중 · 계약은 경기 종료 후 진행할 수 있습니다.")
                    .accessibilityIdentifier("managerTransferContractAvailability")
            } else if let offerBudgetIssue {
                caption(offerBudgetIssue).foregroundStyle(expense)
                    .accessibilityIdentifier("managerTransferContractAvailability")
            }
            if !forReview {
                Button("계산서 보기") { reviewing = true }
                    .buttonStyle(ManagementButtonStyle()).disabled(terms == nil)
                    .accessibilityIdentifier("managerTransferQuote")
            } else {
                layout {
                    if editing {
                        Button("조건 수정") { reviewing = false; error = nil }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                            .accessibilityIdentifier("managerTransferEditTerms")
                    } else if case .sale = editor.mode {
                        Button("제안 거절") { error = perform(.reject(ManagerTransferRules.incomingID(editor.terms, seasonYear: world.seasonYear))) }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                            .accessibilityIdentifier("managerTransferReject")
                    }
                    Button(registering ? "경기 등록" : editing ? "제안 확인" : "거래 확정") {
                        guard !submissionBlocked, let action = action() else { return }
                        if editing {
                            error = nil
                            confirmingOffer = true
                        } else {
                            error = perform(action)
                        }
                    }.buttonStyle(ManagementButtonStyle(compact: true))
                        .disabled(submissionBlocked)
                        .accessibilityIdentifier("managerTransferCommit")
                        .accessibilityFocused($reviewButtonFocused)
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 9)
            .frame(maxWidth: 560).frame(maxWidth: .infinity)
            .background(ManagerInfoPalette.canvas)
            .overlay(alignment: .top) {
                Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1).accessibilityHidden(true)
            }
    }

    private func offerConfirmation(_ terms: ManagerTransferTerms) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14)
        let buttons = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return ZStack {
            Color.black.opacity(0.58).ignoresSafeArea().accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                heading("제안 전 확인")
                    .accessibilityIdentifier("managerTransferConfirmTitle")
                    .accessibilityFocused($confirmationTitleFocused)
                ViewThatFits(in: .vertical) {
                    confirmationDetails(terms).fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        confirmationDetails(terms)
                    }.accessibilityIdentifier("managerTransferConfirmScroll")
                }
                buttons {
                    Button("돌아가기", action: dismissOfferConfirmation)
                        .buttonStyle(ManagementButtonStyle(variant: .secondary, compact: true))
                        .accessibilityIdentifier("managerTransferConfirmBack")
                    Button("제안 보내기", action: sendReviewedOffer)
                        .buttonStyle(ManagementButtonStyle(compact: true))
                        .disabled(submissionBlocked)
                        .accessibilityIdentifier("managerTransferConfirmSend")
                }.fixedSize(horizontal: false, vertical: true).layoutPriority(1)
            }.padding(16).frame(maxWidth: 380)
                .background(ManagerInfoPalette.panel, in: shape)
                .overlay { shape.strokeBorder(gold, lineWidth: 1).allowsHitTesting(false) }
                .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
                .accessibilityIdentifier("managerTransferConfirmDialog")
                .accessibilityAction(.escape) { dismissOfferConfirmation() }
                .task { confirmationTitleFocused = true }
                .padding(.horizontal, 16).padding(.vertical, 24)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func confirmationDetails(_ terms: ManagerTransferTerms) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            caption(endOfContract + "까지 · 주급 " + won(terms.weekly))
                .accessibilityIdentifier("managerTransferConfirmTerms")
            VStack(alignment: .leading, spacing: 4) {
                Text("제안할 때").managementFont(.label).foregroundStyle(gold)
                caption("이적료와 연도별 급여를 예약합니다.")
            }
            Rectangle().fill(ManagerInfoPalette.rule).frame(height: 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("거래가 확정되면").managementFont(.label).foregroundStyle(gold)
                caption(terms.guaranteeThroughYear == 2028
                    ? "이적료는 한 번 지급합니다. 2028년 1~3월 급여는 개막에, 나머지는 월말에 지급합니다."
                    : "이적료는 한 번, 급여는 월말에 지급합니다.")
            }
            caption("지금은 실제 지급되지 않습니다.")
            if let error {
                caption(error).foregroundStyle(expense).accessibilityIdentifier("managerTransferConfirmError")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dismissOfferConfirmation() {
        confirmingOffer = false
        error = nil
        reviewButtonFocused = true
    }

    private func sendReviewedOffer() {
        guard confirmingOffer, !submissionBlocked, let action = action(), case .offer = action else { return }
        error = perform(action)
        if error == nil { confirmingOffer = false }
    }

    private func field(_ label: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            caption(label + " · 만 원")
            TextField(label + " · 만 원", text: value).keyboardType(.numberPad)
                .managementFont(.label).textFieldStyle(.roundedBorder).frame(minHeight: 44)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func receipt(_ terms: ManagerTransferTerms) -> some View {
        let offerID: UUID? = { if case let .finalize(id) = editor.mode { return id }; return nil }()
        let balance = try? ManagerTransferRules.balance(in: world, team: world.controlledClubID, ignoring: offerID)
        let newWages = (try? ManagerTransferRules.weeklyCommitment(terms.weekly, from: world.gameDate, seasonYear: world.seasonYear)) ?? 0
        let freed = outgoing ? (try? ManagerTransferRules.releasedSalary(for: terms, in: world)) ?? 0 : 0
        let delta = outgoing ? terms.fee + freed : -terms.fee - newWages
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 7))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 7))
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                heading("거래가 예산에 미치는 영향").accessibilityIdentifier("managerTransferReceipt")
                if let balance {
                    caption(futureQuoteOnly ? "올해 예상 가용 예산 · 견적" : "확정 후 예상 가용 예산")
                    Text(won(balance.available + delta)).managementFont(.metric).monospacedDigit()
                        .foregroundStyle(gold).fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("managerTransferProjectedBudget")
                    detailLine("현재 가용 예산", won(balance.available))
                } else {
                    caption("구단 재정 원장이 아직 없습니다. 날짜를 진행한 뒤 가용 예산을 확인할 수 있습니다.")
                        .accessibilityIdentifier("managerTransferBudgetUnavailable")
                }
                Text("가용 예산 " + signedWon(delta)).managementFont(.label)
                    .foregroundStyle(outgoing ? mint : expense).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerTransferBudgetDelta")
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(hex: 0x163c3b))
                .overlay(Rectangle().strokeBorder(gold.opacity(0.55)).allowsHitTesting(false))
            layout {
                amountTile(outgoing ? "이적료 입금" : "이적료 지출",
                           value: signedWon(outgoing ? terms.fee : -terms.fee),
                           color: outgoing ? mint : expense, id: "managerTransferFeeTile")
                amountTile(outgoing ? "미래 급여 약정 해제" : "남은 시즌 급여 약정",
                           value: signedWon(outgoing ? freed : -newWages),
                           color: outgoing ? mint : expense, id: "managerTransferWageTile")
            }
            if canChoosePeriod || japan || terms.guaranteeThroughYear != nil { annualBreakdown(terms, balance: balance) }
            VStack(alignment: .leading, spacing: 8) {
                heading("계약 명세")
                detailLine("새 계약 주급", won(terms.weekly))
                detailLine("계약 역할", terms.role.rawValue)
                detailLine("계약 종료", endOfContract)
                if !canChoosePeriod, !outgoing, let balance {
                    detailLine("올해 급여 한도 여유", won(balance.payrollLimit - balance.committed - newWages))
                }
                Divider().overlay(ManagerInfoPalette.rule)
                caption(outgoing ? "이적 전에 발생한 급여는 이전 구단이 지급합니다."
                    : (terms.guaranteeThroughYear == 2028 && !futureQuoteOnly
                        ? "제안을 보낼 때는 지급하지 않습니다. 2028년 1~3월분은 개막에, 나머지는 월말에 지급합니다."
                        : "급여는 게임 월말에 지급합니다. 제안을 보내도 이적료가 바로 차감되지는 않습니다."))
            }.padding(12).background(ManagerInfoPalette.panel)
                .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule).allowsHitTesting(false))
        }
    }

    private func annualBreakdown(_ terms: ManagerTransferTerms, balance: ManagerTransferBalance?) -> some View {
        let reviewedLength: ManagerTransferQuoteLength = japan ? .current : canChoosePeriod ? length : .twoSeasons
        let years = (try? ManagerTransferRules.annualQuote(for: terms, length: reviewedLength, in: world,
                                                          currentBudget: balance, ignoring: reviewedOfferID)) ?? []
        return VStack(alignment: .leading, spacing: 8) {
            heading("연도별 급여 약정")
            caption("전 기간 주급 " + won(terms.weekly) + (terms.guaranteeThroughYear == 2028 && !futureQuoteOnly
                ? " · 2028년 1~3월분 개막 지급, 그 외 월말"
                : " · 월말 지급"))
                .accessibilityIdentifier("managerTransferPayrollSchedule")
            if canChoosePeriod { periodSelection }
            ForEach(years) { year in
                VStack(alignment: .leading, spacing: 4) {
                    detailLine("\(year.year)년 · \(year.days)일", won(year.commitment),
                               valueID: "managerTransferAnnualCommitment-\(year.year)")
                    if let headroom = year.payrollHeadroom {
                        caption(headroom < 0 ? "급여 한도 부족 " + won(-headroom) : "급여 한도 여유 " + won(headroom))
                            .foregroundStyle(headroom < 0 ? expense : mint)
                            .accessibilityIdentifier("managerTransferAnnualBudget-\(year.year)")
                    } else {
                        caption("급여 한도 여유 · 예산 미확정")
                            .accessibilityIdentifier("managerTransferAnnualBudget-\(year.year)")
                    }
                }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(ManagerInfoPalette.canvas)
            }
            if reviewedLength != .current { caption("이후 시즌 급여는 올해 예산에서 차감하지 않습니다.") }
        }.padding(12).background(ManagerInfoPalette.panel)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule).allowsHitTesting(false))
    }

    private func amountTile(_ label: String, value: String, color: Color, id: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            caption(label)
            Text(value).managementFont(.label).monospacedDigit().foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true).accessibilityIdentifier(id)
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(ManagerInfoPalette.panel)
            .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule).allowsHitTesting(false))
    }

    private func heading(_ value: String) -> some View {
        Text(value).managementFont(.sectionTitle).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func caption(_ value: String) -> some View {
        Text(value).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func signedWon(_ value: Int) -> String {
        value == 0 ? won(0) : (value > 0 ? "+" : "−") + won(abs(value))
    }

    private func detailLine(_ key: String, _ value: String, valueID: String? = nil) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Text(key).fixedSize()
                Spacer(minLength: 0)
                detailValue(value, id: valueID).fixedSize()
            }
            VStack(alignment: .leading, spacing: 3) {
                caption(key)
                detailValue(value, id: valueID).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.managementFont(.label)
    }

    @ViewBuilder private func detailValue(_ value: String, id: String?) -> some View {
        if let id { Text(value).monospacedDigit().accessibilityIdentifier(id) }
        else { Text(value).monospacedDigit() }
    }

    private func action() -> ManagerTransferAction? {
        switch editor.mode {
        case let .register(id): return .register(id,replacing:reserve)
        case let .finalize(id): return .confirm(id,reserve:reserve)
        case .buy: return terms.flatMap { ManagerTransferRules.offerForQuote($0, length: length, in: world) }
        case .counter: return terms.map(ManagerTransferAction.offer)
        case .sale: return terms.map(ManagerTransferAction.accept)
        }
    }
}
