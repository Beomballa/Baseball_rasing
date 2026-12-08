import SwiftUI

enum ManagerInfoPalette {
    static let canvas = Color(hex: 0x102e42)
    static let panel = Color(hex: 0x17364a)
    static let ink = Color(hex: 0xf4edda)
    static let muted = Color(hex: 0xb8cbd5)
    static let gold = Color(hex: 0xecc86e)
    static let rule = Color(hex: 0x466476)
}

enum ManagerInfoDisplay {
    static func position(_ player: ManagerWorldPlayer) -> String {
        player.role == .pitcher ? "투수" : (FieldPosition(rawValue: player.position)?.label ?? player.position)
    }

    static func age(_ player: ManagerWorldPlayer, on gameDate: String) -> String {
        guard let birth = try? GameDate(player.birthDate), let current = try? GameDate(gameDate) else { return "나이 확인 불가" }
        return "\(birth.age(startingAt: 0, on: current))세"
    }

    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "확인 불가" }
        return String(format: value.rounded() == value ? "%.0f" : "%.1f", value)
    }

    static func qaValue(_ values: [String: String]) -> String {
        #if DEBUG
        if Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
           ProcessInfo.processInfo.arguments.contains("-app-entry-verification"),
           let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]),
           let value = String(data: data, encoding: .utf8) { return value }
        #endif
        return ""
    }

    static func identity(_ player: ManagerWorldPlayer, gameDate: String) -> [String: String] {
        ["playerID": player.id.uuidString, "teamID": player.teamID, "name": player.name,
         "number": String(player.number), "role": player.role.rawValue, "position": player.position,
         "gameDate": gameDate, "fatigue": String(player.fatigue)]
    }
}

private struct ManagerInfoNumberShirt: View {
    let number: Int
    var large = false
    var body: some View {
        Text(String(number)).managementFont(large ? .metric : .label)
            .foregroundStyle(ManagerInfoPalette.ink)
            .frame(width: large ? 60 : 34, height: large ? 72 : 42)
            .background(Color(hex: 0x284b70), in: Shirt())
            .overlay(alignment: .bottom) {
                Rectangle().fill(ManagerInfoPalette.gold).frame(width: large ? 38 : 21, height: 4)
            }.accessibilityHidden(true)
    }

    private struct Shirt: Shape {
        func path(in rect: CGRect) -> Path {
            let points: [(CGFloat, CGFloat)] = [(0.20, 0), (0.37, 0), (0.43, 0.07), (0.57, 0.07),
                (0.63, 0), (0.80, 0), (1, 0.19), (0.89, 0.38), (0.80, 0.30), (0.80, 1),
                (0.20, 1), (0.20, 0.30), (0.11, 0.38), (0, 0.19)]
            return Path { path in
                path.addLines(points.map { CGPoint(x: rect.minX + $0.0 * rect.width, y: rect.minY + $0.1 * rect.height) })
                path.closeSubpath()
            }
        }
    }
}

struct ManagerInfoPlayerIdentity: View {
    let player: ManagerWorldPlayer
    let gameDate: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) { shirt; text }
            } else {
                HStack(alignment: .center, spacing: 10) { shirt; text }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(ManagerInfoPalette.ink)
    }

    private var shirt: some View { ManagerInfoNumberShirt(number: player.number) }
    private var text: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(player.name).managementFont(.label).fixedSize(horizontal: false, vertical: true)
            Text(ManagerInfoDisplay.position(player) + " · " + ManagerInfoDisplay.age(player, on: gameDate))
                .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                .fixedSize(horizontal: false, vertical: true)
            Text("#" + String(player.number)).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
        }
    }
}

struct ManagerInfoClubSummary: View {
    let teamID: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let club = ClubIdentity.resolve(teamID: teamID)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) { mark(club); text(club) }
            } else {
                HStack(alignment: .center, spacing: 12) { mark(club); text(club) }
            }
        }.foregroundStyle(ManagerInfoPalette.ink).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func mark(_ club: ClubIdentity?) -> some View {
        if let club {
            Image(club.asset).resizable().interpolation(.none).scaledToFit()
                .frame(width: 44, height: 44).accessibilityHidden(true)
        }
    }
    private func text(_ club: ClubIdentity?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(club?.name ?? teamID).managementFont(.label).fixedSize(horizontal: false, vertical: true)
            if let club {
                Text(club.motif).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ManagerInfoAbility: Identifiable {
    let id: String
    let title: String
    let value: Double
    let explanation: String

    static func metrics(_ player: ManagerWorldPlayer) -> [Self] {
        let a = player.abilities
        if player.role == .pitcher {
            return [
                .init(id: "velocity", title: "구속 평가", value: a.velocity, explanation: "공의 빠르기를 나타내는 0~100 평가값입니다. 실제 km/h와 구분합니다."),
                .init(id: "control", title: "제구", value: a.control, explanation: "원하는 코스에 던지는 정확도입니다. 스트라이크 공략과 실투 위험에 관여합니다."),
                .init(id: "stuff", title: "구위", value: a.stuff, explanation: "타자가 공략하기 어려운 공의 위력입니다. 피안타와 피장타 위험에 관여합니다."),
                .init(id: "stamina", title: "지구력", value: a.stamina, explanation: "투구 부담을 견디는 기본 능력입니다. 현재 피로·컨디션과 구분합니다.")
            ]
        }
        return [
            .init(id: "contact", title: "컨택", value: a.contact, explanation: "공을 배트에 맞히는 정확도입니다. 타격 성공과 타구 형성에 관여합니다."),
            .init(id: "power", title: "파워", value: a.power, explanation: "타구에 힘을 싣는 능력입니다. 장타와 비거리에 관여하며 홈런을 보장하지 않습니다."),
            .init(id: "discipline", title: "선구안", value: a.discipline, explanation: "볼과 스트라이크를 구별하는 능력입니다. 볼 고르기와 나쁜 공 스윙 판단에 관여합니다."),
            .init(id: "speed", title: "주력", value: a.speed, explanation: "주루와 수비 이동 속도입니다. 진루와 타구 추적에 관여합니다."),
            .init(id: "defense", title: "수비", value: a.defense, explanation: "타구 반응과 포구 안정성입니다. 수비 범위와 포구 실책 위험에 관여합니다."),
            .init(id: "arm", title: "송구", value: a.arm, explanation: "공을 빠르고 안정적으로 보내는 능력입니다. 송구 시간과 악송구 위험에 관여합니다.")
        ]
    }
}

struct ManagerInfoAbilityPanel: View {
    let player: ManagerWorldPlayer
    var showsExplanations = true

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("핵심 능력").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
            Text("저장된 기본 능력 · 0~100 평가값").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
            ForEach(ManagerInfoAbility.metrics(player)) { metric in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(metric.title).managementFont(.label)
                        Spacer(minLength: 12)
                        Text(ManagerInfoDisplay.number(metric.value)).managementFont(.body).monospacedDigit()
                            .foregroundStyle(ManagerInfoPalette.gold)
                    }
                    GeometryReader { geometry in
                        Rectangle().fill(ManagerInfoPalette.rule.opacity(0.45))
                            .overlay(alignment: .leading) {
                                Rectangle().fill(ManagerInfoPalette.gold)
                                    .frame(width: geometry.size.width * min(100, max(0, metric.value)) / 100)
                            }
                    }.frame(height: 6).accessibilityHidden(true)
                    if showsExplanations {
                        Text(metric.explanation).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }.accessibilityElement(children: .combine)
                    .accessibilityIdentifier("managerAbility-" + player.id.uuidString + "-" + metric.id)
                    .accessibilityValue(ManagerInfoDisplay.number(metric.value))
            }
        }.foregroundStyle(ManagerInfoPalette.ink).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ManagerRosterSeasonSummary {
    struct Stat: Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    let stats: [Stat]
    let note: String?
    let honors: [ManagerSeasonLeader]

    init(player: ManagerWorldPlayer, snapshot: ManagerSeasonSnapshot?, loadFailed: Bool = false,
         honors: [ManagerSeasonLeader] = []) {
        self.honors = honors
        guard let snapshot else {
            stats = []; note = loadFailed ? "시즌 기록 조회 실패" : "시즌 기록 확인 중"
            return
        }
        let partial = snapshot.hasIncompleteCoverage
        if player.role == .pitcher, let record = snapshot.pitchers.first(where: { $0.player.id == player.id }), record.games > 0 {
            stats = [.init(label: "이닝", value: record.counts.innings),
                     .init(label: "탈삼진", value: String(record.counts.strikeouts)),
                     .init(label: "실점", value: String(record.counts.runsAllowed))]
        } else if player.role == .batter, let record = snapshot.batters.first(where: { $0.player.id == player.id }), record.games > 0 {
            stats = [.init(label: "타율", value: record.counts.average.map { String(format: "%.3f", $0) } ?? "미집계"),
                     .init(label: "홈런", value: String(record.counts.homeRuns)), .init(label: "타점", value: String(record.counts.rbi))]
        } else {
            stats = []
        }
        if stats.isEmpty {
            note = partial ? "과거 기록 미수집" : (player.role == .pitcher ? "이번 시즌 등판 없음" : "이번 시즌 출전 없음")
        } else {
            note = partial ? "수집된 경기 기준" : nil
        }
    }

    static func honorTitle(_ honor: ManagerSeasonLeader) -> String {
        (honor.tied ? "공동 " : "") + honor.kind.title(final: honor.isFinal)
    }

    static func honorsByPlayer(in snapshot: ManagerSeasonSnapshot) -> [UUID: [ManagerSeasonLeader]] {
        Dictionary(grouping: snapshot.leaders, by: { $0.record.player.id })
    }
}

/// A read-only roster estimate, expressed in 만원. It is not a contract or budget value.
struct ManagerRosterMarketEstimate: Equatable {
    let lower: Int
    let upper: Int

    static func make(player: ManagerWorldPlayer, on date: String) -> Self? {
        guard let birthday = try? GameDate(player.birthDate), let current = try? GameDate(date),
              birthday <= current else { return nil }
        let values = ManagerInfoAbility.metrics(player).map(\.value)
        guard !values.isEmpty, values.allSatisfy({ (0...100).contains($0) }) else { return nil }
        let rating = Int((values.reduce(0, +) / Double(values.count)).rounded())
        let age = birthday.age(startingAt: 0, on: current)
        let base = max(1_000, (rating - 48) * 500)
        let agePercent = min(21, max(0, 27 - age) * 3)
        let skillPercent = min(25, max(0, rating - 65))
        let center = base * (100 + agePercent + skillPercent)
        let lower = (center * 90 / 1_000_000) * 100
        let upper = ((center * 110 + 999_999) / 1_000_000) * 100
        return Self(lower: lower, upper: upper)
    }

    var label: String { "\(lower.formatted())~\(upper.formatted())만 원" }
}

private struct ManagerRosterPortrait: View {
    let player: ManagerWorldPlayer
    let size: CGFloat

    static func appearance(_ player: ManagerWorldPlayer) -> PlayerAppearance {
        let bits = MatchNPCFielders.hash("manager-roster-face-v1/" + player.id.uuidString)
        var look = PlayerAppearance()
        look.skin = Int(bits % UInt64(PlayerAppearance.skinColors.count))
        look.hair = Int((bits >> 8) % UInt64(PlayerAppearance.hairColors.count))
        look.hairStyle = Int((bits >> 16) % UInt64(PlayerAppearance.hairNames.count))
        look.eyeShape = Int((bits >> 24) % UInt64(PlayerAppearance.eyeNames.count))
        look.browShape = Int((bits >> 32) % UInt64(PlayerAppearance.browNames.count))
        look.expression = Int((bits >> 40) % UInt64(PlayerAppearance.expressionNames.count))
        return look.wearing(teamID: player.teamID)
    }

    var body: some View {
        ManagementPortrait(appearance: Self.appearance(player), role: player.role, number: player.number, detail: .face)
            .padding(3).frame(width: size, height: size)
            .background(ManagerInfoPalette.canvas).overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule))
            .accessibilityHidden(true)
    }
}

private struct ManagerRosterHonorBadges: View {
    let honors: [ManagerSeasonLeader]
    var body: some View {
        if !honors.isEmpty {
            ViewThatFits(in: .horizontal) { HStack(spacing: 6) { badges }; VStack(alignment: .leading, spacing: 6) { badges } }
        }
    }

    private var badges: some View {
        ForEach(honors) { honor in
            Text(ManagerRosterSeasonSummary.honorTitle(honor)).managementFont(.helper)
                .foregroundStyle(honor.isFinal ? ManagerInfoPalette.canvas : ManagerInfoPalette.gold)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.vertical, 4)
                .background(honor.isFinal ? ManagerInfoPalette.gold : ManagerInfoPalette.canvas)
                .overlay(Rectangle().strokeBorder(ManagerInfoPalette.gold))
                .accessibilityIdentifier("managerRosterHonor-" + honor.kind.rawValue)
        }
    }
}

private struct ManagerRosterPrimaryStats: View {
    let summary: ManagerRosterSeasonSummary
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !summary.stats.isEmpty {
                let columns = typeSize.isAccessibilitySize ? 1 : summary.stats.count
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: columns), spacing: 8) {
                    ForEach(summary.stats) { stat in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stat.label).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                            Text(stat.value).managementFont(.label).monospacedDigit()
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityElement(children: .combine)
                    }
                }
            }
            if let note = summary.note { Text(note).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted) }
        }.fixedSize(horizontal: false, vertical: true)
    }
}

@MainActor struct ManagerInfoRosterView: View {
    let world: ManagerWorld
    let teamID: String
    @State private var query = ""
    @State private var kind = "all"
    @State private var snapshot: ManagerSeasonSnapshot?
    @State private var honors: [UUID: [ManagerSeasonLeader]] = [:]
    @State private var recordFailure: String?
    @State private var selectedPlayer: ManagerWorldPlayer?
    @State private var openerID: UUID?
    @FocusState private var searchFocused: Bool
    @AccessibilityFocusState private var focusedPlayer: UUID?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var players: [ManagerWorldPlayer] {
        world.roster(teamID).sorted { $0.number < $1.number }.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            TextField("선수 이름 검색", text: $query).textFieldStyle(.plain)
                .focused($searchFocused).submitLabel(.search).onSubmit { searchFocused = false }
                .managementFont(.body).padding(12).frame(minHeight: 44)
                .background(ManagerInfoPalette.panel).overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
                .accessibilityIdentifier("managerRosterSearch")
            roleFilter
            DisclosureGroup {
                Text("완료 경기의 기록을 집계합니다. 시즌 중에는 선두, 전 구단 일정 완료 후에는 타이틀을 표시합니다. 과거 기록이 비어 있으면 선두를 집계하지 않습니다.")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            } label: {
                Text("선수단 표시 기준").managementFont(.label).frame(minHeight: 44)
                    .accessibilityIdentifier("managerRosterDisplayRules")
            }
            if let recordFailure {
                Text(recordFailure).managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerRosterRecordError")
            }
            ForEach(PlayerRole.allCases) { role in
                if kind == "all" || kind == role.rawValue { group(role) }
            }
        }.foregroundStyle(ManagerInfoPalette.ink).frame(maxWidth: .infinity, alignment: .leading)
            .task(id: world.id.uuidString + ":" + String(world.revision)) {
                do {
                    let latest = try ManagerSeasonRecords.snapshot(in: world)
                    snapshot = latest; honors = ManagerRosterSeasonSummary.honorsByPlayer(in: latest); recordFailure = nil
                } catch {
                    snapshot = nil; honors = [:]; recordFailure = "시즌 기록 조회 실패 · 저장된 명단은 그대로입니다."
                }
            }
            .sheet(item: $selectedPlayer, onDismiss: { focusedPlayer = openerID }) { player in
                ManagerInfoPlayerDetail(player: player, world: world, snapshot: snapshot, summary: seasonSummary(for: player))
            }
    }

    private var roleFilter: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            ForEach(["all", "batter", "pitcher"], id: \.self) { key in
                Button { kind = key } label: {
                    Text(key == "all" ? "전체" : key == "batter" ? "야수" : "투수")
                        .managementFont(.label).frame(maxWidth: .infinity, minHeight: 44).padding(.horizontal, 10)
                        .foregroundStyle(kind == key ? ManagerInfoPalette.canvas : ManagerInfoPalette.ink)
                        .background(kind == key ? ManagerInfoPalette.gold : ManagerInfoPalette.panel)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("managerRosterKind-" + key)
                    .accessibilityAddTraits(kind == key ? [.isSelected] : [])
            }
        }.overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
    }

    private func group(_ role: PlayerRole) -> some View {
        let members = players.filter { $0.role == role }
        return LazyVStack(alignment: .leading, spacing: 8) {
            Text((role == .pitcher ? "투수" : "야수") + " \(members.count)명")
                .managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("managerRosterGroup-" + role.rawValue)
            if members.isEmpty {
                Text("검색 결과가 없습니다.").managementFont(.body).padding(.vertical, 12)
            } else {
                ForEach(members) { player in row(player) }
            }
        }
    }

    private func seasonSummary(for player: ManagerWorldPlayer) -> ManagerRosterSeasonSummary {
        .init(player: player, snapshot: snapshot, loadFailed: recordFailure != nil, honors: honors[player.id] ?? [])
    }

    private func row(_ player: ManagerWorldPlayer) -> some View {
        let summary = seasonSummary(for: player)
        let title = "#\(player.number) · " + ManagerInfoDisplay.position(player)
        let age = ManagerInfoDisplay.age(player, on: world.gameDate)
        let statistics = summary.stats.map { $0.label + " " + $0.value }
        let honorTitles = summary.honors.map(ManagerRosterSeasonSummary.honorTitle)
        let spoken = ([player.name, title, age] + honorTitles + statistics + [summary.note].compactMap { $0 }).joined(separator: ", ")
        var identity = ManagerInfoDisplay.identity(player, gameDate: world.gameDate)
        identity["honors"] = honorTitles.joined(separator: "|")
        identity["primaryStats"] = statistics.joined(separator: "|")
        return Button {
            openerID = player.id; selectedPlayer = player
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    ManagerRosterPortrait(player: player, size: 51)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(player.name).managementFont(.label).foregroundStyle(ManagerInfoPalette.ink)
                        Text(title).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right").foregroundStyle(ManagerInfoPalette.muted).accessibilityHidden(true)
                }
                ManagerRosterHonorBadges(honors: summary.honors)
                ManagerRosterPrimaryStats(summary: summary)
            }.padding(12).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(ManagerInfoPalette.panel).contentShape(Rectangle())
                .overlay(Rectangle().strokeBorder(honorTitles.isEmpty ? ManagerInfoPalette.rule : ManagerInfoPalette.gold, lineWidth: 1))
        }.buttonStyle(.plain)
            .accessibilityLabel(spoken).accessibilityHint("선수 상세 열기")
            .accessibilityIdentifier("managerWorldPlayer-" + player.id.uuidString)
            .accessibilityValue(ManagerInfoDisplay.qaValue(identity))
            .accessibilityFocused($focusedPlayer, equals: player.id)
    }
}

@MainActor struct ManagerInfoPlayerDetail: View {
    let player: ManagerWorldPlayer
    let world: ManagerWorld
    let snapshot: ManagerSeasonSnapshot?
    let summary: ManagerRosterSeasonSummary
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("선수 정보").managementFont(.helper).foregroundStyle(ManagerInfoPalette.gold)
                    Text(player.name).managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("managerRosterPlayerDetail")
                        .accessibilityValue(ManagerInfoDisplay.qaValue(detailValues))
                }
                Spacer(minLength: 0)
                Button { dismiss() } label: {
                    Text("닫기").managementFont(.label)
                        .foregroundStyle(ManagerInfoPalette.ink)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .frame(minWidth: ManagementTheme.Control.hit, minHeight: ManagementTheme.Control.hit)
                        .background(ManagerInfoPalette.panel)
                        .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 1))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("managerRosterPlayerClose")
            }.padding(16).background(ManagerInfoPalette.panel)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    profileCard
                    marketEstimate
                    VStack(alignment: .leading, spacing: 10) {
                        Text(String(world.seasonYear) + " 시즌 요약").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                        ManagerRosterPrimaryStats(summary: summary)
                        detailDisclosure("시즌 상세 기록", id: "managerRosterFullSeasonRecords") { season }
                    }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
                    ManagerInfoAbilityPanel(player: player, showsExplanations: false)
                    detailDisclosure("프로필·기록 표시 기준", id: "managerRosterProfileRules") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("생년월일 \(player.birthDate)")
                            Text("얼굴은 선수 ID로 만든 도트 외형입니다. 투구 손·실제 계약액은 저장되어 있지 않습니다.")
                            Text("예상 몸값은 포지션별 핵심 능력 평균과 현재 나이로 산정한 범위입니다. 시즌 성적·연봉·구단 예산은 반영하지 않습니다.")
                            Text("시즌 선두와 최종 타이틀은 시즌 기록 화면과 같은 기준을 씁니다.")
                            ForEach(ManagerInfoAbility.metrics(player)) { metric in
                                Text(metric.title + " · " + metric.explanation)
                            }
                        }.managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }.accessibilityIdentifier("managerRosterPlayerDetailScroll")
        }.foregroundStyle(ManagerInfoPalette.ink).tint(ManagerInfoPalette.gold)
            .background(ManagerInfoPalette.canvas.ignoresSafeArea()).preferredColorScheme(.dark)
    }

    private var marketEstimate: some View {
        let estimate = ManagerRosterMarketEstimate.make(player: player, on: world.gameDate)
        return VStack(alignment: .leading, spacing: 5) {
            Text("예상 몸값").managementFont(.label).foregroundStyle(ManagerInfoPalette.gold)
            Text(estimate?.label ?? "산정 자료 부족").managementFont(.body).monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("managerRosterMarketEstimate")
                .accessibilityValue(ManagerInfoDisplay.qaValue(estimate.map { ["lower": String($0.lower), "upper": String($0.upper), "unit": "만원"] } ?? [:]))
            Text("참고용 · 실제 연봉·계약액 아님").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private var profileCard: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return VStack(alignment: .leading, spacing: 10) {
            layout {
                ManagerRosterPortrait(player: player, size: 78)
                VStack(alignment: .leading, spacing: 4) {
                    Text("#\(player.number) · " + ManagerInfoDisplay.position(player)).managementFont(.label)
                    Text(ManagerInfoDisplay.age(player, on: world.gameDate) + " · "
                         + (world.battingSides?.values[player.id.uuidString]?.label ?? "타격 방향 미기록"))
                        .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    Text("저장 피로 \(player.fatigue) / 100").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                }.fixedSize(horizontal: false, vertical: true)
            }
            ManagerRosterHonorBadges(honors: summary.honors)
            ManagerInfoClubSummary(teamID: player.teamID)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(ManagerInfoPalette.panel)
    }

    private func detailDisclosure<Content: View>(_ title: String, id: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        DisclosureGroup { content().padding(.top, 8) } label: {
            Text(title).managementFont(.label).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .accessibilityIdentifier(id)
        }
    }

    private var detailValues: [String: String] {
        var values = ManagerInfoDisplay.identity(player, gameDate: world.gameDate)
        let metrics = ManagerInfoAbility.metrics(player)
        values["battingSide"] = world.battingSides?.values[player.id.uuidString]?.rawValue ?? "unrecorded"
        values["abilityCount"] = String(metrics.count)
        values["abilityKeys"] = metrics.map(\.id).joined(separator: ",")
        values["honors"] = summary.honors.map(ManagerRosterSeasonSummary.honorTitle).joined(separator: "|")
        values["primaryStats"] = summary.stats.map { $0.label + " " + $0.value }.joined(separator: "|")
        return values
    }

    @ViewBuilder private var season: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let snapshot, snapshot.worldID == world.id, snapshot.gameDate == world.gameDate {
                Text("완료 \(snapshot.completedMatchCount)경기 · 과거 미수집 \(snapshot.missingPastFixtureCount)경기")
                    .managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerRosterRecordCoverage")
                if snapshot.completedMatchCount == 0 && snapshot.hasIncompleteCoverage {
                    Text("확인된 완료 경기 결과가 없어 시즌 누적 수치를 확인할 수 없습니다.")
                        .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                } else if player.role == .pitcher, let record = snapshot.pitchers.first(where: { $0.player.id == player.id }) {
                    appearance(record.games, partial: snapshot.hasIncompleteCoverage, pitcher: true)
                    statistics([("G · 등판", String(record.games)), ("IP · 이닝", record.counts.innings),
                        ("PIT · 투구", String(record.counts.pitches)), ("BF · 상대 타자", String(record.counts.battersFaced)),
                        ("H · 피안타", String(record.counts.hits)), ("BB · 볼넷", String(record.counts.walks)),
                        ("K · 탈삼진", String(record.counts.strikeouts)), ("R · 실점", String(record.counts.runsAllowed))])
                    Text("ER·ERA·W·L·SV 미집계").managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    Text("IP는 총아웃으로 표시합니다. 0.1이닝은 1아웃이며 십진수 0.1이 아닙니다.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                } else if player.role == .batter, let record = snapshot.batters.first(where: { $0.player.id == player.id }) {
                    appearance(record.games, partial: snapshot.hasIncompleteCoverage, pitcher: false)
                    statistics([("G · 출전", String(record.games)), ("PA · 타석", String(record.counts.plateAppearances)),
                        ("AB · 타수", String(record.counts.atBats)), ("H · 안타", String(record.counts.hits)),
                        ("HR · 홈런", String(record.counts.homeRuns)), ("RBI · 타점", String(record.counts.rbi)),
                        ("R · 득점", String(record.counts.runs)), ("BB · 볼넷", String(record.counts.walks)),
                        ("K · 삼진", String(record.counts.strikeouts)),
                        ("AVG · 타율", record.counts.average.map { String(format: "%.3f", $0) } ?? "미집계")])
                    Text("AVG는 누적 안타 ÷ 누적 타수입니다. 타수가 없으면 0이 아닌 미집계로 표시합니다.")
                        .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("이 선수의 시즌 기록을 확인할 수 없습니다.").managementFont(.body)
                }
            } else {
                Text("시즌 기록 조회 실패 · 기록을 0으로 추정하지 않습니다.")
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func appearance(_ games: Int, partial: Bool, pitcher: Bool) -> some View {
        let title = partial && games == 0 ? "수집분 출전 확인 없음 · 과거 미수집" : games == 0 ? (pitcher ? "아직 등판 없음" : "아직 출전 없음") : "\(games)경기 " + (pitcher ? "등판" : "출전") + (partial ? " · 수집분 잠정" : "")
        return Text(title).managementFont(.label).fixedSize(horizontal: false, vertical: true)
    }

    private func statistics(_ values: [(String, String)]) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: typeSize.isAccessibilitySize ? 1 : 2), alignment: .leading, spacing: 0) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                VStack(alignment: .leading, spacing: 8) {
                    Text(value.0).managementFont(.helper).foregroundStyle(ManagerInfoPalette.muted)
                    Text(value.1).managementFont(.body).monospacedDigit()
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(Rectangle().strokeBorder(ManagerInfoPalette.rule, lineWidth: 0.5))
                    .accessibilityElement(children: .combine)
            }
        }
    }
}
