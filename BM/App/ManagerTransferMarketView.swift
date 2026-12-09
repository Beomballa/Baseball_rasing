import SwiftUI

@MainActor struct ManagerTransferMarketView: View {
    let world: ManagerWorld
    let perform: (ManagerTransferCommand) throws -> Void
    @State private var page = "선수 탐색"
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
            Text("국내 1군 · 상대 구단").managementFont(.sectionTitle).foregroundStyle(gold)
            Picker("구단", selection: $team) {
                Text("모든 타 구단").tag("")
                ForEach(world.rules.teamIDs.filter { $0 != own }, id: \.self) { Text(name($0)).tag($0) }
            }.pickerStyle(.menu).accessibilityIdentifier("managerTransferTeam")
            Picker("포지션", selection: $position) {
                ForEach(["전체","투수","야수"], id: \.self) { Text($0).tag($0) }
            }.pickerStyle(.menu).accessibilityIdentifier("managerTransferPosition")
            let players = world.marketPlayers(world.players).filter {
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
                            detail(name(p.teamID))
                            amount("협상 기준 이적료",initial.fee)
                        }.padding(10).background(panel).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("managerTransferCandidate-" + p.id.uuidString)
                }
            }
            detail("다년 계약·타 리그·감독직은 이번 국내 시장 범위에 포함되지 않습니다.")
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
                   let p = world.marketPlayers(world.players).first(where: { $0.id == terms.playerID }) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(p.name + " · " + name(terms.buyerID)).managementFont(.label)
                        detail(entry.command.date == world.gameDate ? "다음 날짜 심사 대기" : "조건 재검토 가능")
                        amount("이적료",terms.fee)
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
                        detail(entry.command.date + " · " + name(terms.sellerID) + " → " + name(terms.buyerID))
                        amount("확정 이적료",terms.fee)
                    }.padding(10).background(panel).accessibilityIdentifier("managerTransferCompleted")
                }
            }
        }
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
    @State private var reviewing = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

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
                         fee:f*10_000,weekly:w*10_000,role:role,buyerReserveID:reserve)
        }
        var copy = editor.terms
        copy.buyerReserveID = reserve
        return copy
    }
    private func won(_ value: Int) -> String { value.formatted() + "원" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ManagerInfoPlayerIdentity(player:editor.player,gameDate:world.gameDate)
                    if registering {
                        Text("예비 명단 선수의 경기 등록만 바꿉니다. 계약과 급여는 그대로입니다.")
                            .managementFont(.helper)
                    } else if editing && !reviewing {
                        field("제안 이적료 · 만 원",value:$fee)
                        field("제안 주급 · 만 원",value:$weekly)
                        Picker("계약 역할",selection:$role) {
                            ForEach(ManagerTransferRole.choices(for:editor.player),id:\.self) { Text($0.rawValue).tag($0) }
                        }
                        Text("계약 종료 · 2026년 12월 31일").managementFont(.label)
                    }
                    if editableRoster {
                        Picker("등록 제외할 선수",selection:$reserve) {
                            Text("선택하기").tag(UUID?.none)
                            ForEach(world.roster(world.controlledClubID)) { Text($0.name + " · #" + String($0.number)).tag(Optional($0.id)) }
                        }.accessibilityIdentifier("managerTransferReservePicker")
                        Text("제외한 선수는 예비 명단으로 이동하며 기존 계약과 급여는 유지됩니다.")
                            .managementFont(.helper)
                    }
                    if reviewing || !editing, let terms, !registering { receipt(terms) }
                    if let error { Text(error).managementFont(.helper).fixedSize(horizontal:false,vertical:true).accessibilityIdentifier("managerTransferContractError") }
                    if editing && !reviewing {
                        Button("계산서 보기") { reviewing = true }
                            .buttonStyle(ManagementButtonStyle()).disabled(terms == nil)
                            .accessibilityIdentifier("managerTransferQuote")
                    } else {
                        Button(registering ? "경기 등록" : editing ? "제안 보내기" : "거래 확정") {
                            guard let action = action() else { return }
                            error = perform(action)
                        }.buttonStyle(ManagementButtonStyle())
                            .disabled(!ManagerTransferRules.isOpen(world) || world.play?.activeMatch != nil || (editableRoster && reserve == nil))
                            .accessibilityIdentifier("managerTransferCommit")
                        if editing { Button("조건 수정") { reviewing = false; error = nil }.buttonStyle(ManagementButtonStyle(variant:.secondary)) }
                        if case .sale = editor.mode {
                            Button("제안 거절") { error = perform(.reject(ManagerTransferRules.incomingID(editor.terms))) }
                                .buttonStyle(ManagementButtonStyle(variant:.secondary)).accessibilityIdentifier("managerTransferReject")
                        }
                    }
                }.frame(maxWidth:520).padding(16).frame(maxWidth:.infinity,alignment:.center)
            }.background(ManagerInfoPalette.canvas).accessibilityIdentifier("managerTransferContractScroll")
                .navigationTitle(registering ? "경기 등록" : reviewing || !editing ? "계약 계산서" : "선수 계약")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("닫기") { dismiss() } } }
        }.preferredColorScheme(.dark).foregroundStyle(ManagerInfoPalette.ink)
    }

    private func field(_ label: String, value: Binding<String>) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).managementFont(.label)
            TextField(label,text:value).keyboardType(.numberPad).textFieldStyle(.roundedBorder)
        }
    }

    private func receipt(_ terms: ManagerTransferTerms) -> some View {
        let offerID: UUID? = { if case let .finalize(id) = editor.mode { return id }; return nil }()
        let balance = try? ManagerTransferRules.balance(in:world,team:world.controlledClubID,ignoring:offerID)
        let newWages = (try? ManagerTransferRules.weeklyCommitment(terms.weekly,from:world.gameDate)) ?? 0
        let freed = outgoing ? (try? ManagerTransferRules.releasedSalary(for:terms,in:world)) ?? 0 : 0
        let delta = outgoing ? terms.fee + freed : -terms.fee-newWages
        return VStack(alignment:.leading,spacing:7) {
            Text("확정 시점 예상").managementFont(.sectionTitle).foregroundStyle(ManagerInfoPalette.gold)
            line(outgoing ? "받는 이적료" : "낼 이적료",won(terms.fee))
            line(outgoing ? "해제할 미래 급여" : "이번 시즌 남은 급여",won(outgoing ? freed : newWages))
            line("새 계약 주급",won(terms.weekly))
            line("새 계약 역할",terms.role.rawValue)
            line("계약 종료일","2026-12-31")
            if let balance { line("확정 후 가용 자금",won(balance.available + delta)) }
            if !outgoing, let balance { line("올해 급여 한도 여유",won(balance.payrollLimit - balance.committed - newWages)) }
            Text(outgoing ? "이적 전에 발생한 급여는 우리 구단이 지급합니다." : "주급 기준으로 계산하고 게임의 월말에 지급합니다. 제안으로는 이적료가 실제 차감되지 않습니다.")
                .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
        }.padding(12).background(ManagerInfoPalette.panel).accessibilityIdentifier("managerTransferReceipt")
    }

    private func line(_ key: String,_ value: String) -> some View {
        ViewThatFits(in:.horizontal) {
            HStack { Text(key).fixedSize(); Spacer(); Text(value).fixedSize().monospacedDigit() }
            VStack(alignment:.leading,spacing:3) { Text(key); Text(value).monospacedDigit() }
        }.managementFont(.label)
    }

    private func action() -> ManagerTransferAction? {
        switch editor.mode {
        case let .register(id): return .register(id,replacing:reserve)
        case let .finalize(id): return .confirm(id,reserve:reserve)
        case .buy,.counter: return terms.map(ManagerTransferAction.offer)
        case .sale: return terms.map(ManagerTransferAction.accept)
        }
    }
}
