import SwiftUI

/// V287 A uses the saved world. Browsing never runs a game, advances a date or commits state.
struct ManagerHomeView: View {
    let career: ManagerCareer
    let profileURL: URL
    var write: ManagerWorldStore.Write = { try $0.write(to: $1, options: .atomic) }
    let onReturn: () -> Void
    @State private var world: ManagerWorld?
    @State private var failure: String?
    @State private var page: String?
    @State private var opener: String?
    @State private var showingPreparation = false
    @AccessibilityFocusState private var focused: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private let ink = Color(hex: 0xfff4dc)
    private let gold = Color(hex: 0xffda89)
    private let panel = Color(hex: 0x17334e)

    var body: some View {
        GeometryReader { viewport in
          VStack(spacing: 0) {
            header(width: viewport.size.width)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        identity
                        if let failure {
                            VStack(spacing: 16) {
                                Text(failure).managementFont(.body).accessibilityIdentifier("managerWorldError")
                                Button("다시 불러오기", action: load)
                                    .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier("managerWorldRetry")
                            }.padding(20)
                        } else if let world {
                            if let page { destination(page, world: world) }
                            else { dashboard(world) }
                        } else {
                            ProgressView("운영 자료 불러오는 중").padding(24)
                        }
                    }.frame(width: viewport.size.width)
                }.accessibilityIdentifier("managerWorldScroll")
                    .frame(width: viewport.size.width)
                    .onChange(of: page) { old, new in
                        if new == nil, let opener { proxy.scrollTo(opener, anchor: .center) }
                        else { proxy.scrollTo("worldTitle", anchor: .top) }
                        focused = new == nil ? opener : "destination"
                    }
            }
          }.frame(width: viewport.size.width, height: viewport.size.height)
        }
        .foregroundStyle(ink).tint(gold)
        .background {
            GeometryReader { viewport in
                Image("EntryLocker").resizable().interpolation(.none).scaledToFill()
                    .frame(width: viewport.size.width, height: viewport.size.height).clipped()
            }.ignoresSafeArea()
        }
        .background(Color(hex: 0x251b16)).preferredColorScheme(.dark)
        .task { load() }
        .fullScreenCover(isPresented: $showingPreparation, onDismiss: reloadWorld) {
            if let world {
                ManagerPreparationView(career: career, profileURL: profileURL, initialWorld: world, write: write,
                    onChange: { self.world = $0 }, onClose: { showingPreparation = false })
            }
        }
    }

    private func header(width: CGFloat) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    EntryBrand(width: min(180, width * 0.48), proportion: 1)
                    navigationButton
                }
            } else {
                HStack(spacing: 12) {
                    EntryBrand(width: min(180, width * 0.46), proportion: 1)
                    Spacer(minLength: 0)
                    navigationButton
                }
            }
        }.padding(12).frame(width: width).background(Color(hex: 0x2d2018))
    }

    @ViewBuilder private var navigationButton: some View {
        if page != nil {
            Button("감독실") { page = nil }
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerWorldReturn")
        } else {
            Button("감독 선택", action: onReturn)
                .buttonStyle(ManagementButtonStyle(variant: .secondary))
                .accessibilityIdentifier("managerReturnToRoster").accessibilityValue(qaValue(career.id.uuidString))
        }
    }

    private var identity: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { clubIdentity; Spacer(minLength: 0); dateLabel }
            VStack(alignment: .leading, spacing: 8) { clubIdentity; dateLabel }
        }.padding(16).background(panel)
            .id("worldTitle")
    }

    private var clubIdentity: some View {
        HStack(spacing: 10) {
            if let club = ClubIdentity.resolve(teamID: career.teamID) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit().frame(width: 48, height: 48).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(clubName(career.teamID)).managementFont(.sectionTitle).accessibilityIdentifier("managerOpenedClub")
                HStack(spacing: 6) {
                    Text(career.name + " 감독").accessibilityIdentifier("managerOpenedName")
                    Text("국내 1군")
                }.managementFont(.label)
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dateLabel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("진행일").managementFont(.helper)
            Text(world?.gameDate ?? (failure == nil ? "확인 중" : "조회 실패")).managementFont(.label)
                .foregroundStyle(gold).accessibilityIdentifier("managerOpenedDate")
                .accessibilityLabel("진행일 " + (world?.gameDate ?? (failure == nil ? "확인 중" : "조회 실패")))
        }.fixedSize()
    }

    private func dashboard(_ world: ManagerWorld) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                Text(world.nextFixture?.date == world.gameDate ? "오늘의 경기" : "다음 경기")
                    .managementFont(.sectionTitle).foregroundStyle(gold).accessibilityIdentifier("managerFixtureHeading")
                if let fixture = world.nextFixture {
                    GeometryReader { area in
                      ZStack {
                        Image("ManagerStadiumA").resizable().interpolation(.none).scaledToFill()
                            .frame(width: area.size.width, height: area.size.height).clipped()
                        HStack(spacing: 8) {
                            team(fixture.homeID, role: "홈")
                            Text("VS").managementFont(.metric).foregroundStyle(gold)
                            team(fixture.awayID, role: "원정")
                        }.padding(12).background(Color.black.opacity(0.68))
                      }.frame(width: area.size.width, height: area.size.height)
                    }.frame(height: 205)
                    Text("\(fixture.date) · \(fixture.round)번째 경기")
                        .managementFont(.label).accessibilityIdentifier("managerNextFixture")
                        .accessibilityValue(qaValue(fixture.id.uuidString))
                    HStack {
                        Text("우리 팀 선발")
                        Spacer()
                        let confirmation = world.preparation?.confirmations.first { $0.fixtureID == fixture.id }
                        let starter = confirmation.flatMap { saved in world.players.first { $0.id == saved.starterID } }
                        Text(starter?.name ?? "미확정").accessibilityIdentifier("managerConfirmedStarter")
                            .accessibilityValue(qaValue(starter?.id.uuidString ?? ""))
                    }.managementFont(.label)
                    Button("경기 준비") { show("prepare") }
                        .buttonStyle(ManagementButtonStyle()).accessibilityIdentifier("managerWorldPrepare")
                        .accessibilityFocused($focused, equals: "prepare").id("prepare")
                } else {
                    Text("남은 일정이 없습니다. 시즌 기록은 경기 연결 후 집계됩니다.").managementFont(.body)
                }
            }.padding(16).background(panel)
            VStack(spacing: 10) {
                if typeSize.isAccessibilitySize {
                    ForEach(["roster", "training", "market", "season"], id: \.self) { menu($0) }
                } else {
                    HStack(spacing: 10) { menu("roster"); menu("training") }
                    HStack(spacing: 10) { menu("market"); menu("season") }
                }
            }.padding(16)
            Text("선수단 \(world.roster(career.teamID).count)명 · 시즌 \(world.rules.gamesPerTeam)경기")
                .managementFont(.label).padding(12).background(Color(hex: 0x36271c))
                .accessibilityIdentifier("managerWorldSummary")
                .accessibilityValue(qaValue(world.id.uuidString + "/" + String(world.revision)))
        }
    }

    private func team(_ id: String, role: String) -> some View {
        VStack(spacing: 6) {
            if let club = ClubIdentity.resolve(teamID: id) {
                Image(club.asset).resizable().interpolation(.none).scaledToFit().frame(height: 65).accessibilityHidden(true)
            }
            Text(role).managementFont(.helper).foregroundStyle(gold)
            Text(clubName(id)).managementFont(.label).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity)
    }

    private func menu(_ key: String) -> some View {
        Button { show(key) } label: {
            VStack(alignment: .leading, spacing: 5) {
                Text(title(key)).managementFont(.sectionTitle)
                Text(["roster": "등록 명단", "training": "훈련 계획", "market": "영입 후보", "season": "일정과 순위"][key]!)
                    .managementFont(.label).foregroundStyle(Color(hex: 0xe3caaa))
            }.frame(maxWidth: .infinity, minHeight: 56, alignment: .leading).padding(12).contentShape(Rectangle())
        }.buttonStyle(.plain).background(Color(hex: 0x36271c))
            .overlay(Rectangle().strokeBorder(Color(hex: 0xbd9362), lineWidth: 1))
            .accessibilityIdentifier("managerWorld-" + key).accessibilityFocused($focused, equals: key).id(key)
    }

    private func destination(_ key: String, world: ManagerWorld) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title(key)).managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("managerWorldPageTitle").accessibilityFocused($focused, equals: "destination")
                Spacer(minLength: 0)
            }
            if key == "roster" {
                Text("\(world.roster(career.teamID).count)명 · 투수 12명 · 야수 14명")
                    .managementFont(.label).accessibilityIdentifier("managerRosterCount")
                ForEach(world.roster(career.teamID)) { player in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("#\(player.number) \(player.name)").managementFont(.sectionTitle)
                        Text(player.role == .pitcher ? "투수" : "타자 · " + (FieldPosition(rawValue: player.position)?.label ?? player.position))
                            .managementFont(.label)
                        Text(player.role == .pitcher
                            ? "구속 능력 \(Int(player.abilities.velocity)) · 제구 \(Int(player.abilities.control))"
                            : "정확도 \(Int(player.abilities.contact)) · 장타 \(Int(player.abilities.power))")
                            .managementFont(.label)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(panel)
                        .accessibilityElement(children: .combine).accessibilityIdentifier("managerWorldPlayer-" + player.id.uuidString)
                }
            } else if key == "season" {
                Text("2026 시즌 · \(world.controlledFixtures.count)경기 · 순위 집계 전")
                    .managementFont(.label).accessibilityIdentifier("managerSeasonCount")
                ForEach(world.controlledFixtures) { fixture in
                    Text(fixture.date + " · " + clubName(fixture.homeID) + "(홈) / " + clubName(fixture.awayID) + "(원정)")
                        .managementFont(.body).frame(maxWidth: .infinity, alignment: .leading).padding(12).background(panel)
                        .accessibilityIdentifier("managerWorldFixture-" + fixture.id.uuidString)
                }
            } else {
                Text(key == "training" ? "훈련 계획과 성장 처리는 아직 연결되지 않았습니다." : "영입 후보·계약·예산은 아직 연결되지 않았습니다.")
                    .managementFont(.body)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func show(_ key: String) {
        opener = key
        if key == "prepare" { showingPreparation = true }
        else { page = key }
    }
    private func title(_ key: String) -> String {
        ["prepare": "경기 준비", "roster": "선수단", "training": "훈련", "market": "영입 시장", "season": "시즌"] [key] ?? "감독실"
    }
    private func clubName(_ id: String) -> String { ClubIdentity.resolve(teamID: id)?.name ?? id }
    private func qaValue(_ value: String) -> String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-app-entry-verification") { return value }
        #endif
        return ""
    }
    private func load() {
        do {
            world = try ManagerWorldStore(profileURL: profileURL, write: write).open(for: career)
            failure = nil
        } catch { failure = error.localizedDescription; world = nil }
    }
    private func reloadWorld() {
        do {
            guard let stored = try ManagerWorldStore(profileURL: profileURL, write: write).load(for: career) else {
                throw ManagerWorldError.missingWorld
            }
            world = stored; failure = nil; focused = "prepare"
        } catch { failure = error.localizedDescription; world = nil }
    }
}
