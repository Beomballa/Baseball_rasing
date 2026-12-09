import SwiftUI
import SwiftData
import UIKit

/// Approved locker entry and V286 C player frame. Selection remains transient.
struct AppEntryView: View {
    let schools: [School]
    var loadRows: @MainActor (ModelContext) throws -> [PlayerEntrySummary] = PlayerEntrySummary.load
    var loadDetail: @MainActor (UUID, ModelContext) throws -> PlayerEntryDetail = { try PlayerEntryDetail.load(id: $0, in: $1) }
    var saveCreatedPlayer: CalendarProgression.Save = { try $0.save() }
    var managerStoreURL: URL?
    var managerWrite: ManagerCareerStore.Write = { try $0.write(to: $1, options: .atomic) }
    var managerWorldWrite: ManagerWorldStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupWrite: ManagerBackupStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupPointerWrite: ManagerBackupStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupImportData: (() throws -> Data)?
    var backupExport: ((Data) throws -> Void)?
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingPlayers = false
    @State private var showingManager = false
    @State private var rows: [PlayerEntrySummary] = []
    @State private var failure: String?
    @State private var selectedID: UUID?
    @State private var expandedID: UUID?
    @State private var detail: Result<PlayerEntryDetail, Error>?
    @State private var opened: OpenedCareer?
    @State private var showCreation = false
    @State private var registering = false
    @State private var showSettings = false
    @AccessibilityFocusState private var focused: String?

    private struct OpenedCareer: Identifiable { let id: UUID }
    private var active: [PlayerEntrySummary] { rows.filter { !$0.player.isRetired } }
    private var retired: [PlayerEntrySummary] { rows.filter { $0.player.isRetired } }
    private var selected: PlayerEntrySummary? { active.first { $0.id == selectedID } }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                if showingPlayers {
                    playerFrame(width: geometry.size.width, height: geometry.size.height)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            EntryBrand(width: geometry.size.width, proportion: 0.76)
                            modes(width: geometry.size.width, height: geometry.size.height)
                        }
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                        .background(alignment: .top) { EntryBackdrop() }
                    }
                    .background(EntryPalette.canvas)
                }
            }
            .toolbar {
                if !showingPlayers {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("설정 · 저장") { showSettings = true }
                            .accessibilityIdentifier("entrySaveProtection")
                    }
                }
            }
            .toolbar(showingPlayers ? .hidden : .visible, for: .navigationBar)
            .toolbarBackground(EntryPalette.canvas, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .tint(EntryPalette.gold).foregroundStyle(EntryPalette.ink).preferredColorScheme(.dark)
        .sheet(isPresented: $showSettings, onDismiss: reload) { SaveProtectionView() }
        .sheet(isPresented: $showCreation, onDismiss: reload) {
            NavigationStack {
                PlayerCreationView(schools: schools, availableRoles: PlayerRole.allCases.filter { role in
                    !active.contains { $0.player.role == role }
                }, onSaving: { registering = $0 }, saveCreatedPlayer: saveCreatedPlayer) { id in
                    selectedID = id; showCreation = false
                }
                .toolbar {
                    ManagementToolbarAction(title: "닫기", identifier: "entryCloseCreation", placement: .cancellationAction,
                                            disabled: registering) { showCreation = false }
                }
            }
        }
        .fullScreenCover(isPresented: $showingManager, onDismiss: { focused = "manager" }) {
            ManagerEntryView(storeURL: managerStoreURL, write: managerWrite, worldWrite: managerWorldWrite,
                             backupWrite: backupWrite, backupPointerWrite: backupPointerWrite,
                             backupImportData: backupImportData, backupExport: backupExport) { showingManager = false }
        }
        .fullScreenCover(item: $opened, onDismiss: {
            reload(); focused = selectedID?.uuidString
        }) { target in
            CareerRootView(schools: schools, initialPlayerID: target.id) { currentID in
                if let currentID { selectedID = currentID }
                opened = nil
            }
        }
        .gameMusic(.menu, priority: 10)
    }

    private func modes(width: CGFloat, height: CGFloat) -> some View {
        HStack(alignment: .bottom, spacing: 0) {
            modeButton(manager: false, width: width, height: height)
            modeButton(manager: true, width: width, height: height)
        }
        .frame(minHeight: max(420, height - width * 0.28), alignment: .bottom)
    }

    private func modeButton(manager: Bool, width: CGFloat, height: CGFloat) -> some View {
        Button {
            focused = nil
            if manager { showingManager = true }
            else { selectedID = nil; reload(); showingPlayers = true; focused = "roster" }
        } label: {
            VStack(spacing: width * 0.01) {
                Spacer(minLength: 0)
                if let image = EntryArt.role(manager: manager) {
                    Image(uiImage: image).resizable().interpolation(.none).scaledToFit()
                        .frame(height: width * 0.49).accessibilityHidden(true)
                }
                VStack(spacing: 10) {
                    Text(manager ? "감독 모드" : "선수 모드").font(ManagementPixelFont.readable(.sectionTitle))
                        .foregroundStyle(EntryPalette.gold)
                    Text(manager ? "팀 이끌기" : "직접 뛰기").font(ManagementPixelFont.readable(.label))
                }
                .frame(maxWidth: .infinity, minHeight: max(120, height * 0.2)).padding(.vertical, 8)
                .background(manager ? Color(hex: 0x103d39) : Color(hex: 0x133653))
                .overlay(Rectangle().strokeBorder(Color(hex: 0xad925f), lineWidth: 2).padding(3))
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(manager ? "감독 모드, 팀 이끌기" : "선수 모드, 직접 뛰기")
        .accessibilityIdentifier(manager ? "entryManagerMode" : "entryPlayerMode")
        .accessibilityFocused($focused, equals: manager ? "manager" : "player")
    }

    private func playerFrame(width: CGFloat, height: CGFloat) -> some View {
        let inset: CGFloat = width < 350 ? 12 : 18
        return VStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { playerLogo(width: width); Spacer(minLength: 0); playerSettings }
                VStack(alignment: .trailing, spacing: 8) {
                    HStack { playerLogo(width: width); Spacer(minLength: 0) }
                    playerSettings
                }
            }
            // Short lists and their actions stay together; long details scroll between the fixed header and actions.
            ViewThatFits(in: .vertical) {
                VStack(spacing: 16) { roster(width: width); playerActions(width: width) }
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 16) {
                    ScrollView { roster(width: width).padding(.bottom, 4) }
                        .accessibilityIdentifier("entryRosterScroll")
                    playerActions(width: width)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, inset).padding(.top, 8).padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            Image("EntryLocker").resizable().interpolation(.none).scaledToFill()
                .frame(width: width, height: height).clipped().accessibilityHidden(true)
        }
        .background(EntryWoodPalette.canvas.ignoresSafeArea())
        .foregroundStyle(EntryWoodPalette.ink).tint(EntryWoodPalette.accent)
    }

    private func playerLogo(width: CGFloat) -> some View {
        Image("EntryTitle").resizable().interpolation(.none).scaledToFit()
            .frame(width: width * 0.54, height: width * 0.36)
            .frame(height: width * 0.21).clipped().accessibilityLabel("베이스볼 로드")
    }

    private var playerSettings: some View {
        Button("설정 · 저장") { showSettings = true }
            .buttonStyle(EntryWoodButtonStyle(wide: false, compact: true))
            .fixedSize(horizontal: true, vertical: true)
            .accessibilityIdentifier("entrySaveProtection")
    }

    private func roster(width: CGFloat) -> some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Rectangle().fill(EntryWoodPalette.border).frame(height: 1)
                Text("진행할 선수 선택").font(ManagementPixelFont.readable(.screenTitle))
                    .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.center).layoutPriority(1)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("entryRosterHeading")
                    .accessibilityFocused($focused, equals: "roster")
                Rectangle().fill(EntryWoodPalette.border).frame(height: 1)
            }.padding(12).background(EntryWoodPalette.header)
                .overlay(Rectangle().strokeBorder(EntryWoodPalette.border, lineWidth: 1))
            if let failure {
                VStack(spacing: 18) {
                    Text("선수 명단을 확인할 수 없습니다").managementFont(.sectionTitle)
                        .accessibilityIdentifier("entryRosterFailure")
                    Text(failure).managementFont(.body)
                    Button("다시 확인", action: reload).buttonStyle(EntryWoodButtonStyle(primary: true))
                        .accessibilityIdentifier("entryRetryRoster")
                }.padding(20).background(EntryWoodPalette.panel)
            } else if active.isEmpty {
                Text("진행 중인 선수가 없습니다").font(ManagementPixelFont.readable(.sectionTitle))
                    .multilineTextAlignment(.center).padding(24).background(EntryWoodPalette.panel)
                    .accessibilityIdentifier("entryEmptyRoster")
            } else {
                VStack(spacing: 14) {
                    ForEach(active) { row in entry(row, width: width) }
                }
            }
            if failure == nil {
                if active.count < PlayerRole.allCases.count {
                    Button("새 선수 만들기") { showCreation = true }
                        .buttonStyle(EntryWoodButtonStyle())
                        .accessibilityIdentifier("entryCreatePlayer")
                }
                if !retired.isEmpty {
                    DisclosureGroup {
                        ForEach(retired) { row in
                            Button("\(row.player.name) · \(row.player.role.label) · 기록 보기") { opened = .init(id: row.id) }
                                .buttonStyle(EntryWoodButtonStyle())
                                .accessibilityIdentifier("entryArchive-" + row.id.uuidString)
                        }
                    } label: {
                        Text("은퇴 선수 기록 · \(retired.count)명").accessibilityIdentifier("entryRetiredRecords")
                    }.padding(12).background(EntryWoodPalette.panel)
                }
            }
        }
    }

    private func playerActions(width: CGFloat) -> some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 8) { playerBack; playerContinue }
            } else {
                HStack(spacing: 10) {
                    playerBack.frame(width: (width - (width < 350 ? 24 : 36) - 10) / 2.6)
                    playerContinue
                }
            }
        }
    }

    private var playerBack: some View {
        Button("모드 선택") {
            showingPlayers = false; selectedID = nil; expandedID = nil; detail = nil; focused = "player"
        }
        .buttonStyle(EntryWoodButtonStyle()).accessibilityIdentifier("entryBackToModes")
    }

    private var playerContinue: some View {
        Button(selected.map { $0.player.name + " 계속하기" } ?? "계속하기") {
            guard let selected else { return }
            focused = nil; opened = .init(id: selected.id)
        }
        .buttonStyle(EntryWoodButtonStyle(primary: true)).disabled(selected == nil || failure != nil)
        .accessibilityIdentifier("entryContinue")
    }

    private func entry(_ row: PlayerEntrySummary, width: CGFloat) -> some View {
        let chosen = selectedID == row.id
        let expanded = expandedID == row.id
        return VStack(spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button { selectedID = row.id } label: {
                    VStack(alignment: .leading, spacing: 12) {
                        if typeSize.isAccessibilitySize { Color.clear.frame(height: 44).accessibilityHidden(true) }
                        HStack(alignment: .top, spacing: 12) {
                            teamMark(row).frame(width: 52, height: 52)
                            VStack(alignment: .leading, spacing: 8) {
                                Text(row.player.name).font(ManagementPixelFont.readable(.screenTitle)).foregroundStyle(EntryWoodPalette.name)
                                roleLabel(row)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.padding(.trailing, typeSize.isAccessibilitySize ? 0 : 100)
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                Text(row.affiliation.name).font(ManagementPixelFont.readable(.body))
                                Spacer(minLength: 0); EntryOverallLabel(overall: row.overall)
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Text(row.affiliation.name).font(ManagementPixelFont.readable(.body))
                                EntryOverallLabel(overall: row.overall)
                            }
                        }
                        Rectangle().fill(EntryWoodPalette.border).frame(height: 1)
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("진행일 · " + row.player.gameDate).font(ManagementPixelFont.readable(.label))
                                .foregroundStyle(EntryWoodPalette.muted)
                            Spacer(minLength: 0)
                            Image(systemName: chosen ? "checkmark.square.fill" : "square")
                                .foregroundStyle(EntryWoodPalette.accent).accessibilityHidden(true)
                        }
                    }
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                    .padding(16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(row.player.name), \(row.player.role.label), \(row.player.roleDetail), 오버롤 \(row.overall.text), \(row.affiliation.name), 진행일 \(row.player.gameDate)")
                .accessibilityAddTraits(chosen ? [.isSelected] : [])
                .accessibilityIdentifier("entryPlayer-" + row.id.uuidString)
                .accessibilityFocused($focused, equals: row.id.uuidString)
                Button {
                    if expanded { expandedID = nil; detail = nil }
                    else { expandedID = row.id; detail = Result { try loadDetail(row.id, context) } }
                    focused = "detail-" + row.id.uuidString
                } label: {
                    HStack(spacing: 6) {
                        Text(expanded ? "상세 접기" : "상세 보기")
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").accessibilityHidden(true)
                    }.font(ManagementPixelFont.readable(.label)).frame(minHeight: 44)
                        .padding(.horizontal, 8).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(EntryWoodPalette.accent)
                .background(EntryWoodPalette.button)
                .overlay(Rectangle().strokeBorder(EntryWoodPalette.border, lineWidth: 1))
                .padding(.trailing, 8).padding(.top, 8)
                .accessibilityLabel(row.player.name + " 상세 정보")
                .accessibilityValue(expanded ? "펼쳐짐" : "접힘")
                .accessibilityHint("두 번 탭하면 " + (expanded ? "상세 정보를 접습니다" : "얼굴, 능력치와 시즌 기록을 펼칩니다"))
                .accessibilityIdentifier("entryDetails-" + row.id.uuidString)
                .accessibilityFocused($focused, equals: "detail-" + row.id.uuidString)
            }
            if expanded {
                Rectangle().fill(EntryWoodPalette.border).frame(height: 1).accessibilityHidden(true)
                EntryPlayerDetailPanel(detail: detail, playerID: row.id, retry: {
                    detail = Result { try loadDetail(row.id, context) }
                }, close: {
                    expandedID = nil; detail = nil; focused = "detail-" + row.id.uuidString
                }).padding(16).background(EntryWoodPalette.detail)
            }
        }
        .background(EntryWoodPalette.panel)
        .overlay(Rectangle().strokeBorder(chosen ? EntryWoodPalette.accent : EntryWoodPalette.border, lineWidth: chosen ? 2 : 1))
        .compositingGroup()
        .shadow(color: Color(hex: 0x1e1712), radius: 0, x: 0, y: 3)
    }

    private func roleLabel(_ row: PlayerEntrySummary) -> some View {
        Text(row.player.role.label + " · " + row.player.roleDetail)
            .font(ManagementPixelFont.readable(.label)).foregroundStyle(EntryWoodPalette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func teamMark(_ row: PlayerEntrySummary) -> some View {
        if let club = ClubIdentity.resolve(name: row.affiliation.name) {
            Image(club.asset).resizable().interpolation(.none).scaledToFit().accessibilityHidden(true)
        } else if let team = row.affiliation.appearance.uniformTeamID,
                  let school = schools.first(where: { $0.id == team }) {
            SchoolCrest(school: school).accessibilityHidden(true)
        } else {
            PixelPlayer(appearance: row.affiliation.appearance).accessibilityHidden(true)
        }
    }

    private func reload() {
        do {
            rows = try loadRows(context); failure = nil
            if !active.contains(where: { $0.id == selectedID }) { selectedID = nil }
            if let expandedID {
                if active.contains(where: { $0.id == expandedID }) { detail = Result { try loadDetail(expandedID, context) } }
                else { self.expandedID = nil; detail = nil }
            }
        } catch { rows = []; failure = error.localizedDescription; expandedID = nil; detail = nil }
    }
}

private enum EntryWoodPalette {
    static let canvas = Color(hex: 0x251b16)
    static let header = Color(hex: 0x302217)
    static let panel = Color(hex: 0x362920).opacity(0.97)
    static let detail = Color(hex: 0x281f1a)
    static let border = Color(hex: 0xbd9362)
    static let line = Color(hex: 0x846345)
    static let ink = Color(hex: 0xfff2da)
    static let name = Color(hex: 0xfff8e7)
    static let muted = Color(hex: 0xe3caaa)
    static let accent = Color(hex: 0xffdc86)
    static let button = Color(hex: 0x503826)
    static let primary = Color(hex: 0xffdb94)
    static let primaryInk = Color(hex: 0x352317)
    static let disabled = Color(hex: 0x463426)
    static let disabledInk = Color(hex: 0xd8c2ae)
}

private struct EntryWoodButtonStyle: ButtonStyle {
    var primary = false
    var wide = true
    var compact = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(ManagementPixelFont.readable(compact ? .label : .body))
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 10)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: compact ? 44 : ManagementTheme.Control.primaryHeight)
            .foregroundStyle(enabled ? (primary ? EntryWoodPalette.primaryInk : EntryWoodPalette.ink) : EntryWoodPalette.disabledInk)
            .background(enabled ? (primary ? EntryWoodPalette.primary : EntryWoodPalette.button) : EntryWoodPalette.disabled)
            .overlay(Rectangle().strokeBorder(primary && enabled ? EntryWoodPalette.primary : EntryWoodPalette.border, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.9 : 1).contentShape(Rectangle())
    }
}

private struct EntryPlayerDetailPanel: View {
    let detail: Result<PlayerEntryDetail, Error>?
    let playerID: UUID
    let retry: () -> Void
    let close: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if case .success(let value)? = detail {
                HStack(alignment: .center, spacing: 16) {
                    ManagementPortrait(appearance: value.appearance, role: value.role, number: value.number)
                        .frame(width: 96, height: 96)
                        .background(EntryWoodPalette.detail)
                        .accessibilityElement(children: .ignore).accessibilityHidden(false)
                        .accessibilityLabel(value.name + "의 저장된 선수 얼굴")
                        .accessibilityIdentifier("entryDetailPortrait")
                    VStack(alignment: .leading, spacing: 8) {
                        Text(value.name).font(ManagementPixelFont.readable(.sectionTitle))
                        Text("#\(value.number) · \(value.role.label) · \(value.roleDetail)")
                            .font(ManagementPixelFont.readable(.label)).foregroundStyle(EntryWoodPalette.muted)
                    }.fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("entryDetailIdentity")
                .accessibilityValue(value.id.uuidString)
                VStack(alignment: .leading, spacing: 12) {
                    Text("현재 능력치").font(ManagementPixelFont.readable(.sectionTitle)).accessibilityAddTraits(.isHeader)
                    if value.axes.count == 6 {
                        EntryAbilityRadar(values: value.axes)
                    } else {
                        Text("능력치 · " + value.overall.text).font(ManagementPixelFont.readable(.body))
                            .accessibilityIdentifier("entryDetailAbilityStatus")
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("\(String(value.year)) 시즌 기록").font(ManagementPixelFont.readable(.sectionTitle))
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("entryDetailSeasonHeading")
                    switch value.season {
                    case .recorded(let totals, _):
                        if totals.games == 0 {
                            Text("완료한 개인 출전 기록이 없습니다.").font(ManagementPixelFont.readable(.body))
                                .accessibilityIdentifier("entryDetailSeasonEmpty")
                        }
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 12) {
                            ForEach(Array(value.seasonMetrics.enumerated()), id: \.offset) { _, metric in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(metric.0).font(ManagementPixelFont.readable(.label)).foregroundStyle(EntryWoodPalette.muted)
                                    Text(metric.1).font(ManagementPixelFont.readable(.metric)).monospacedDigit()
                                        .foregroundStyle(EntryWoodPalette.accent)
                                }.frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                                    .padding(12).background(EntryWoodPalette.detail)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(metric.0 + " " + metric.1)
                                    .accessibilityIdentifier("entryDetailMetric-" + metric.0)
                            }
                        }
                    case .unrecorded:
                        Text("시즌 기록 · 미기록").font(ManagementPixelFont.readable(.body))
                            .accessibilityIdentifier("entryDetailSeasonStatus")
                    case .unavailable:
                        Text("시즌 기록 · 조회 실패").font(ManagementPixelFont.readable(.body))
                            .accessibilityIdentifier("entryDetailSeasonStatus")
                        retryButton
                    }
                    Text("선택 연도의 완료한 내 공식 출전만 합산합니다. 미완료·비출전·다른 팀 자동 경기·평가전은 제외합니다.")
                        .font(ManagementPixelFont.readable(.helper)).foregroundStyle(EntryWoodPalette.muted)
                        .accessibilityIdentifier("entryDetailSeasonScope")
                }
            } else {
                Text("상세 정보를 확인할 수 없습니다").font(ManagementPixelFont.readable(.sectionTitle))
                    .accessibilityIdentifier("entryDetailFailure")
                retryButton
            }
            Button("상세 정보 접기", action: close)
                .buttonStyle(EntryWoodButtonStyle())
                .accessibilityIdentifier("entryDetailClose")
        }.frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("entryDetailPanel-" + playerID.uuidString)
    }

    private var retryButton: some View {
        Button("상세 정보 다시 확인", action: retry).buttonStyle(EntryWoodButtonStyle())
            .accessibilityIdentifier("entryDetailRetry")
    }
}

private struct EntryAbilityRadar: View {
    let values: [HomeAbilityValue]
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        VStack(spacing: 12) {
            GeometryReader { geometry in
                let size = geometry.size
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = typeSize.isAccessibilitySize ? min(size.width, size.height) * 0.42
                    : min(min(size.width, size.height) * 0.30, max(0, (size.width / 2 - 44) / 1.24))
                ZStack {
                    Canvas { context, _ in
                        func point(_ index: Int, _ score: Double) -> CGPoint {
                            let angle = Double(index) * .pi / 3 - .pi / 2
                            return CGPoint(x: center.x + cos(angle) * radius * score / 100,
                                           y: center.y + sin(angle) * radius * score / 100)
                        }
                        func polygon(_ scores: [Double]) -> Path {
                            Path { path in
                                for (index, score) in scores.enumerated() {
                                    let position = point(index, score)
                                    if index == 0 { path.move(to: position) } else { path.addLine(to: position) }
                                }
                                path.closeSubpath()
                            }
                        }
                        for score in [25.0, 50, 75, 100] {
                            context.stroke(polygon(Array(repeating: score, count: 6)), with: .color(EntryWoodPalette.line), lineWidth: 1)
                        }
                        for index in 0..<6 {
                            var axis = Path(); axis.move(to: center); axis.addLine(to: point(index, 100))
                            context.stroke(axis, with: .color(EntryWoodPalette.line), lineWidth: 1)
                        }
                        let current = polygon(values.map(\.current))
                        context.fill(current, with: .color(EntryWoodPalette.accent.opacity(0.22)))
                        context.stroke(current, with: .color(EntryWoodPalette.accent), lineWidth: 2)
                    }
                    if !typeSize.isAccessibilitySize {
                        ForEach(Array(values.enumerated()), id: \.element.id) { index, value in
                            let angle = Double(index) * .pi / 3 - .pi / 2
                            VStack(spacing: 4) {
                                Text(value.label).foregroundStyle(EntryWoodPalette.muted)
                                Text(value.current.formatted(.number.precision(.fractionLength(1)))).foregroundStyle(EntryWoodPalette.accent)
                            }.font(ManagementPixelFont.readable(.helper)).monospacedDigit().frame(width: 80)
                                .position(x: center.x + cos(angle) * radius * 1.43,
                                          y: center.y + sin(angle) * radius * 1.43)
                        }
                    }
                }
            }.frame(height: 270)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("주요 6축 능력치, 최대 100. " + values.map { "\($0.label) \($0.current.formatted(.number.precision(.fractionLength(1))))" }.joined(separator: ", "))
                .accessibilityIdentifier("entryDetailRadar")
            if typeSize.isAccessibilitySize {
                ForEach(values) { value in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(value.label); Spacer(minLength: 8)
                        Text(value.current.formatted(.number.precision(.fractionLength(1)))).monospacedDigit().foregroundStyle(EntryWoodPalette.accent)
                    }.font(ManagementPixelFont.readable(.body)).accessibilityElement(children: .combine)
                }
            }
            Text("MAX 100 · 현재 능력").font(ManagementPixelFont.readable(.helper)).foregroundStyle(EntryWoodPalette.muted)
        }
    }
}

#if DEBUG
/// Dedicated QA bundle and UUID store only; it cannot open the normal player's container.
struct AppEntryVerification: View {
    @State private var container: ModelContainer?
    @State private var protection: SaveProtection?
    @State private var creationFailureRemaining = true
    @State private var managerFailureRemaining = true
    @State private var detailFailureRemaining = true
    @State private var managerURL: URL?
    @State private var backupArchiveURL: URL?
    @State private var backupFailureRemaining = true
    @State private var schools: [School] = []
    @State private var error: String?
    private var scenario: String {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-entry-scenario"), args.indices.contains(index + 1) else { return "list" }
        return args[index + 1]
    }
    private var managerScenario: String {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: "-entry-manager-scenario"), args.indices.contains(index + 1) else { return "empty" }
        return args[index + 1]
    }
    var body: some View {
        Group {
            if scenario == "loading" { AppEntryLoadingView() }
            else if let container {
                AppEntryView(schools: schools, loadRows: { context in
                    if scenario == "failure" { throw CocoaError(.fileReadCorruptFile) }
                    return try PlayerEntrySummary.load(in: context)
                }, loadDetail: { id, context in
                    if scenario == "detail-failure", detailFailureRemaining {
                        detailFailureRemaining = false
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    return try PlayerEntryDetail.load(id: id, in: context)
                }, saveCreatedPlayer: { context in
                    if scenario == "creation-failure", creationFailureRemaining {
                        creationFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    try context.save()
                }, managerStoreURL: managerURL, managerWrite: { data, url in
                    if managerScenario == "write-failure", managerFailureRemaining {
                        managerFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    try data.write(to: url, options: .atomic)
                }, managerWorldWrite: { data, url in
                    if managerScenario == "world-write-failure", managerFailureRemaining {
                        managerFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    if managerScenario == "lineup-write-failure", managerFailureRemaining,
                       let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], object["preparation"] != nil {
                        managerFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    if managerScenario == "training-write-failure", managerFailureRemaining,
                       let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], object["training"] != nil {
                        managerFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    if managerScenario == "inplay-failure", managerFailureRemaining,
                       let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let play = object["play"] as? [String: Any],
                       let receipts = play["receipts"] as? [[String: Any]],
                       receipts.last.map({ ($0["command"] as? [String: Any])?["plateAppearance"] != nil }) == true {
                        managerFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    if managerScenario == "batting-change-failure", managerFailureRemaining,
                       let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let play = object["play"] as? [String: Any],
                       let receipts = play["receipts"] as? [[String: Any]],
                       receipts.last.map({ ($0["command"] as? [String: Any])?["changeBatter"] != nil }) == true {
                        managerFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    if managerScenario == "tactics-failure", managerFailureRemaining,
                       let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let play = object["play"] as? [String: Any],
                       let receipts = play["receipts"] as? [[String: Any]],
                       receipts.last.map({ ($0["command"] as? [String: Any])?["setTactics"] != nil }) == true {
                        managerFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    if managerScenario == "inplay-half-failure", managerFailureRemaining,
                       let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let play = object["play"] as? [String: Any],
                       let receipts = play["receipts"] as? [[String: Any]],
                       receipts.last.map({ ($0["command"] as? [String: Any])?["advance"] != nil }) == true {
                        managerFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    if managerScenario == "pitching-failure", managerFailureRemaining,
                       let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let old = try? Data(contentsOf: url),
                       let previous = try? JSONSerialization.jsonObject(with: old) as? [String: Any] {
                        func manualChanges(_ value: [String: Any]) -> Int {
                            let play = value["play"] as? [String: Any]
                            let matches = play?["matches"] as? [[String: Any]] ?? []
                            return matches.reduce(0) { count, match in
                                let game = match["game"] as? [String: Any]
                                let pitching = game?["pitching"] as? [String: Any]
                                let changes = pitching?["changes"] as? [[String: Any]] ?? []
                                return count + changes.filter { $0["source"] as? String == "manual" }.count
                            }
                        }
                        if manualChanges(object) > manualChanges(previous) {
                            managerFailureRemaining = false
                            throw CocoaError(.fileWriteOutOfSpace)
                        }
                    }
                    if managerScenario == "match-write-failure", managerFailureRemaining,
                       let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let play = object["play"] as? [String: Any], let matches = play["matches"] as? [[String: Any]],
                       matches.contains(where: { ($0["game"] as? [String: Any])?["complete"] as? Bool == true }) {
                        let old = try Data(contentsOf: url)
                        let saved = try JSONSerialization.jsonObject(with: old) as? [String: Any]
                        let savedPlay = saved?["play"] as? [String: Any]
                        let savedMatches = savedPlay?["matches"] as? [[String: Any]] ?? []
                        let oldCompleted = savedMatches.filter { ($0["game"] as? [String: Any])?["complete"] as? Bool == true }.count
                        let newCompleted = matches.filter { ($0["game"] as? [String: Any])?["complete"] as? Bool == true }.count
                        if newCompleted > oldCompleted {
                            managerFailureRemaining = false
                            throw CocoaError(.fileWriteOutOfSpace)
                        }
                    }
                    try data.write(to: url, options: .atomic)
                }, backupWrite: { data, url in
                    if managerScenario == "recovery-retry", let managerURL,
                       url.path.contains(".manager-generations-v1/"), url.lastPathComponent == "profiles-v1.json" {
                        let marker = managerURL.appendingPathExtension("qa-recovery-write-used")
                        if !FileManager.default.fileExists(atPath: marker.path) {
                            try Data("injected-once".utf8).write(to: marker, options: .atomic)
                            throw CocoaError(.fileWriteOutOfSpace)
                        }
                    }
                    if managerScenario == "backup-write-failure", backupFailureRemaining,
                       url.path.contains(".manager-generations-v1/") {
                        backupFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    try data.write(to: url, options: .atomic)
                }, backupPointerWrite: { data, url in
                    if managerScenario == "backup-pointer-failure", backupFailureRemaining {
                        backupFailureRemaining = false
                        throw CocoaError(.fileWriteOutOfSpace)
                    }
                    try data.write(to: url, options: .atomic)
                }, backupImportData: managerScenario.hasPrefix("backup-") ? {
                    guard let backupArchiveURL else { throw CocoaError(.fileReadNoSuchFile) }
                    return try Data(contentsOf: backupArchiveURL)
                } : nil, backupExport: managerScenario.hasPrefix("backup-") ? { data in
                    guard let managerURL else { throw CocoaError(.fileWriteNoPermission) }
                    try data.write(to: managerURL.appendingPathExtension("qa-export.json"), options: .atomic)
                } : nil).modelContainer(protection?.container ?? container)
                    .environment(\.saveProtection, protection).id(protection?.generation)
            } else if let error { Text(error).accessibilityIdentifier("entryQAError") }
            else { AppEntryLoadingView() }
        }.task { if container == nil && error == nil { prepare() } }
    }
    /// Fresh QA session only. The read-only season screen never invokes these match commands.
    @MainActor private func prepareSeasonWorld(_ career: ManagerCareer, profileURL: URL, sample: String) throws {
        let store = ManagerWorldStore(profileURL: profileURL)
        var world = try store.open(for: career)
        if sample == "season-empty" { return }
        if sample == "season-partial" || sample == "season-legacy" {
            var legacy = world; legacy.gameDate = "2026-04-02"; legacy.revision += 1
            try store.commit(legacy, for: career, expectedRevision: world.revision)
            if sample == "season-legacy" { return }
            world = try store.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: legacy.revision,
                expectedGameDate: legacy.gameDate, kind: .nextGameDate), for: career)
        }
        let marketReady = sample == "market-ready"
        let rounds = marketReady ? 15 : sample == "season-leaders" ? 4 : sample == "season-records" ? 2 : 1
        for round in 0..<rounds {
            let lineup = ManagerLineupRules.suggest(in: world)
            if world.preparation?.defaults == nil {
                world = try store.saveDefaults(ManagerSaveLineupCommand(id: UUID(), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, lineup: lineup), for: career)
            }
            guard let fixture = world.nextFixture, let starter = lineup.rotation.first else { throw ManagerWorldError.invalidFile }
            world = try store.confirmFixture(ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: starter), for: career)
            guard let confirmed = world.preparation?.confirmations.first(where: { $0.fixtureID == fixture.id }) else { throw ManagerWorldError.invalidFile }
            world = try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: fixture.id, confirmationID: confirmed.id), for: career)
            for _ in 0..<20 {
                guard let active = world.play?.activeMatch else { break }
                world = try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, fixtureID: active.game.fixture.id, expectedEventCount: active.game.events.count), for: career)
            }
            guard world.play?.activeMatch == nil else { throw ManagerMatchError.plateAppearanceLimit }
            if round + 1 < rounds {
                world = try store.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, kind: .nextGameDate), for: career)
            }
        }
        if marketReady {
            world = try store.advanceDate(.init(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, kind: .oneDay), for: career)
            guard let sale = ManagerTransferRules.incoming(in: world).first else { throw ManagerWorldError.invalidFile }
            world = try store.transfer(.init(id: UUID(), revision: world.revision, date: world.gameDate,
                action: .accept(sale)), for: career)
            guard world.roster(world.controlledClubID).count == 25,
                  let player = world.marketPlayers(world.players).first(where: { $0.teamID != world.controlledClubID }) else {
                throw ManagerWorldError.invalidFile
            }
            let baseline = ManagerTransferRules.conditions(for: player, in: world, buyer: world.controlledClubID)
            let offer = ManagerTransferTerms(playerID: baseline.playerID, buyerID: baseline.buyerID,
                sellerID: baseline.sellerID, fee: 10_000, weekly: 10_000, role: baseline.role)
            try ManagerTransferRules.requireBudget(offer, in: world)
            _ = try ManagerTransferRules.proposedChanges(offer, in: world)
        }
        if sample == "season-records" {
            world = try store.advanceDate(ManagerAdvanceDateCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, kind: .nextGameDate), for: career)
            let lineup = ManagerLineupRules.suggest(in: world)
            guard let fixture = world.nextFixture, let starter = lineup.rotation.first else { throw ManagerWorldError.invalidFile }
            world = try store.confirmFixture(ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: starter), for: career)
            guard let confirmed = world.preparation?.confirmations.first(where: { $0.fixtureID == fixture.id }) else { throw ManagerWorldError.invalidFile }
            world = try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: fixture.id, confirmationID: confirmed.id), for: career)
            world = try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: fixture.id, expectedEventCount: 0), for: career)
        }
    }

    /// The forced opponent burden belongs only to this fresh QA fixture, before any game snapshot exists.
    @MainActor private func preparePitchingWorld(_ career: ManagerCareer, profileURL: URL) throws {
        let store = ManagerWorldStore(profileURL: profileURL)
        var world = try store.open(for: career)
        guard let fixture = world.nextFixture else { throw ManagerWorldError.invalidFile }
        let opponentID = fixture.homeID == career.teamID ? fixture.awayID : fixture.homeID
        let opponentRotation = Set(ManagerLineupRules.suggest(roster: world.roster(opponentID)).rotation)
        var seeded = world
        for index in seeded.players.indices where opponentRotation.contains(seeded.players[index].id) {
            seeded.players[index].fatigue = 50
        }
        seeded.revision += 1
        try store.commit(seeded, for: career, expectedRevision: world.revision)
        world = seeded
        let lineup = ManagerLineupRules.suggest(in: world)
        guard let starter = lineup.rotation.first else { throw ManagerWorldError.invalidFile }
        let confirmation = ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: starter)
        world = try store.confirmFixture(confirmation, for: career)
        world = try store.startMatch(ManagerStartMatchCommand(id: UUID(), expectedRevision: world.revision,
            expectedGameDate: world.gameDate, fixtureID: fixture.id, confirmationID: confirmation.id), for: career)
        for _ in 0..<4 {
            guard let game = world.play?.activeMatch?.game else { throw ManagerPlayError.invalidTransition }
            if game.canChangePitcher(teamID: career.teamID) { return }
            world = try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: fixture.id, expectedEventCount: game.events.count), for: career)
        }
        throw ManagerPlayError.invalidTransition
    }

    /// Fresh, deterministic QA careers only. Progress is produced by the same public match commands.
    @MainActor private func prepareInplayWorld(_ career: ManagerCareer, profileURL: URL, ending: Bool) throws {
        try preparePitchingWorld(career, profileURL: profileURL)
        let store = ManagerWorldStore(profileURL: profileURL)
        guard var world = try store.load(for: career), let initial = world.play?.activeMatch?.game else {
            throw ManagerPlayError.invalidTransition
        }
        if ending {
            while let game = world.play?.activeMatch?.game, game.half < 16 {
                world = try store.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
                    expectedGameDate: world.gameDate, fixtureID: game.fixture.id,
                    expectedEventCount: game.events.count), for: career)
            }
        }
        let targetHalf = initial.half + 2
        for _ in 0..<100 {
            guard let game = world.play?.activeMatch?.game else { throw ManagerPlayError.invalidTransition }
            if ending {
                var forecast = game
                try ManagerMatchEngine.advancePlateAppearance(&forecast)
                if forecast.complete {
                    // The primary ending fixture must exercise the ninth inning's last out,
                    // rather than passing the regression through a walk-off score.
                    if career.teamID == "pro-stars" {
                        guard (16...17).contains(game.half), game.outs == 2,
                              forecast.events.last?.outsAdded == 1,
                              forecast.events.last?.outsBefore == 2 else {
                            throw ManagerPlayError.invalidTransition
                        }
                    }
                    return
                }
            } else if game.half >= targetHalf, game.canChangePitcher(teamID: career.teamID),
                      game.events.contains(where: { $0.presentation?.play != nil }) { return }
            world = try store.advancePlateAppearance(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: game.fixture.id,
                expectedEventCount: game.events.count), for: career)
        }
        throw ManagerMatchError.plateAppearanceLimit
    }

    /// Stop at an actual own-team boundary with a legal bench alternative, without changing a result.
    @MainActor private func prepareBatterChangeWorld(_ career: ManagerCareer, profileURL: URL) throws {
        let store = ManagerWorldStore(profileURL: profileURL)
        guard var world = try store.load(for: career) else { throw ManagerPlayError.invalidTransition }
        for _ in 0..<90 {
            guard let game = world.play?.activeMatch?.game else { throw ManagerPlayError.invalidTransition }
            if game.canChangeBatter(teamID: career.teamID) { return }
            world = try store.advancePlateAppearance(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: world.revision,
                expectedGameDate: world.gameDate, fixtureID: game.fixture.id, expectedEventCount: game.events.count), for: career)
        }
        throw ManagerMatchError.plateAppearanceLimit
    }

    @MainActor private func prepare() {
        do {
            let args = ProcessInfo.processInfo.arguments
            guard Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa",
                  let index = args.firstIndex(of: "-entry-session"), args.indices.contains(index + 1),
                  let session = UUID(uuidString: args[index + 1]) else { throw CocoaError(.fileReadNoPermission) }
            schools = try SchoolCatalog.load()
            let managerFile = FileManager.default.temporaryDirectory.appendingPathComponent("manager-entry-qa-" + session.uuidString + ".json")
            if managerScenario == "failure", !FileManager.default.fileExists(atPath: managerFile.path) {
                try Data("invalid QA manager profile".utf8).write(to: managerFile, options: .atomic)
            }
            if ["list", "world-write-failure", "world-corrupt", "world-rest-day", "lineup-write-failure", "match-ready", "match-write-failure", "season-records", "season-leaders", "season-empty", "season-partial", "season-legacy", "market-ready", "training-ready", "training-write-failure", "training-active", "club-ai-ready", "club-ai-active", "pitching", "pitching-failure", "inplay", "inplay-failure", "inplay-half-failure", "inplay-ending", "tactics", "tactics-failure", "batting-change", "batting-change-failure"].contains(managerScenario), !FileManager.default.fileExists(atPath: managerFile.path) {
                let managers = ManagerCareerStore(url: managerFile)
                for teamID in ["pro-stars", "pro-gears"] {
                    var draft: ManagerDraft
                    if managerScenario.hasPrefix("inplay") || managerScenario.hasPrefix("tactics") || managerScenario.hasPrefix("batting-change") {
                        draft = ManagerDraft(id: ManagerWorldGeneration.identity("manager-inplay-qa/" + teamID))
                    } else if managerScenario == "market-ready" {
                        draft = ManagerDraft(id: ManagerWorldGeneration.identity("manager-market-qa/" + teamID))
                    } else { draft = ManagerDraft() }
                    draft.name = "한지훈"; draft.teamID = teamID
                    _ = try managers.create(draft)
                }
                if ["match-ready", "match-write-failure"].contains(managerScenario) {
                    for career in try managers.load() {
                        let worlds = ManagerWorldStore(profileURL: managerFile)
                        var world = try worlds.open(for: career)
                        let lineup = ManagerLineupRules.suggest(in: world)
                        world = try worlds.saveDefaults(ManagerSaveLineupCommand(id: UUID(), expectedRevision: world.revision,
                            expectedGameDate: world.gameDate, lineup: lineup), for: career)
                        guard let fixture = world.nextFixture, let starter = lineup.rotation.first else { throw ManagerWorldError.invalidFile }
                        _ = try worlds.confirmFixture(ManagerConfirmLineupCommand(id: UUID(), expectedRevision: world.revision,
                            expectedGameDate: world.gameDate, fixtureID: fixture.id, lineup: lineup, starterID: starter), for: career)
                    }
                }
                if ["season-records", "season-leaders", "season-empty", "season-partial", "season-legacy", "market-ready"].contains(managerScenario) {
                    for (index, career) in try managers.load().enumerated() {
                        try prepareSeasonWorld(career, profileURL: managerFile, sample: index == 0 ? managerScenario : "season-empty")
                    }
                }
                if managerScenario.hasPrefix("training-") || managerScenario.hasPrefix("club-ai-") {
                    for (index, career) in try managers.load().enumerated() {
                        let sample = index == 0 ? (["training-active", "club-ai-active"].contains(managerScenario) ? "season-records" : "training-ready") : "season-empty"
                        try prepareSeasonWorld(career, profileURL: managerFile, sample: sample)
                    }
                }
                if managerScenario.hasPrefix("inplay") || managerScenario.hasPrefix("tactics") || managerScenario.hasPrefix("batting-change") {
                    for career in try managers.load() {
                        try prepareInplayWorld(career, profileURL: managerFile, ending: managerScenario == "inplay-ending")
                        if managerScenario.hasPrefix("batting-change") { try prepareBatterChangeWorld(career, profileURL: managerFile) }
                    }
                }
                if managerScenario == "pitching" || managerScenario == "pitching-failure" {
                    for career in try managers.load() {
                        try preparePitchingWorld(career, profileURL: managerFile)
                    }
                }
                if managerScenario == "world-corrupt", let career = try managers.load().first {
                    let worlds = ManagerWorldStore(profileURL: managerFile)
                    try FileManager.default.createDirectory(at: worlds.directory, withIntermediateDirectories: true)
                    try Data("invalid QA world".utf8).write(to: worlds.url(for: career.id), options: .atomic)
                }
                if managerScenario == "world-rest-day", let career = try managers.load().first {
                    let worlds = ManagerWorldStore(profileURL: managerFile)
                    var world = try worlds.open(for: career)
                    world.gameDate = "2026-04-02"; world.revision = 1
                    try worlds.commit(world, for: career, expectedRevision: 0)
                }
            }
            if managerScenario == "coach-upgrade", !FileManager.default.fileExists(atPath: managerFile.path) {
                let managers = ManagerCareerStore(url: managerFile)
                // This isolated QA seed produces a real Lv.4 failure after two guaranteed upgrades.
                var draft = ManagerDraft(id: UUID(uuidString: "A3560000-0000-4000-8000-000000000065")!)
                draft.name = "한지훈"; draft.teamID = "pro-falcons"
                let career = try managers.create(draft)
                try prepareSeasonWorld(career, profileURL: managerFile, sample: "training-ready")
                let worlds = ManagerWorldStore(profileURL: managerFile)
                guard let initial = try worlds.load(for: career) else { throw ManagerWorldError.missingWorld }
                _ = try worlds.advanceDate(.init(id: UUID(), expectedRevision: initial.revision,
                                                 expectedGameDate: initial.gameDate, kind: .nextGameDate), for: career)
            }
            if managerScenario.hasPrefix("backup-") || managerScenario.hasPrefix("recovery-") {
                let archive = managerFile.appendingPathExtension("qa-import.json")
                if !FileManager.default.fileExists(atPath: managerFile.path) {
                    let managers = ManagerCareerStore(url: managerFile)
                    var first = ManagerDraft(id: UUID(uuidString: "A0B00001-0000-4000-8000-000000000001")!)
                    first.name = "백업감독"; first.teamID = "pro-stars"
                    let career = try managers.create(first)
                    try prepareSeasonWorld(career, profileURL: managerFile, sample: "season-records")
                    let service = ManagerBackupStore(profileURL: managerFile)
                    try service.exportData().write(to: archive, options: .atomic)
                    let worlds = ManagerWorldStore(profileURL: managerFile)
                    if let current = try worlds.load(for: career), let active = current.play?.activeMatch {
                        _ = try worlds.advanceMatch(ManagerAdvanceMatchCommand(id: UUID(), expectedRevision: current.revision,
                            expectedGameDate: current.gameDate, fixtureID: active.game.fixture.id,
                            expectedEventCount: active.game.events.count), for: career)
                    }
                    var second = ManagerDraft(id: UUID(uuidString: "A0B00002-0000-4000-8000-000000000002")!)
                    second.name = "보존감독"; second.teamID = "pro-gears"
                    _ = try worlds.open(for: managers.create(second))
                    if managerScenario == "backup-corrupt-current" {
                        try Data("damaged QA world retained for restoration".utf8).write(to: worlds.url(for: career.id), options: .atomic)
                    }
                    if managerScenario == "backup-invalid-import" {
                        try Data("invalid QA backup".utf8).write(to: archive, options: .atomic)
                    }
                    if ["recovery-pointer", "recovery-retry"].contains(managerScenario) {
                        _ = try service.commit(service.prepareImport(Data(contentsOf: archive)))
                        try Data("damaged QA active pointer; retain original bytes".utf8)
                            .write(to: managerFile.appendingPathExtension("active-v1.json"), options: .atomic)
                    }
                    if managerScenario == "recovery-prepared" {
                        let stopped = ManagerBackupStore(profileURL: managerFile, pointerWrite: { _, _ in
                            throw CocoaError(.fileWriteOutOfSpace)
                        })
                        let candidate = try stopped.prepareImport(Data(contentsOf: archive))
                        do {
                            _ = try stopped.commit(candidate)
                            throw CocoaError(.fileWriteUnknown)
                        } catch ManagerBackupError.operationFailed { }
                        let seal: [String: Any] = ["version": 1, "operationID": candidate.operationID.uuidString,
                            "sourceFingerprint": candidate.currentFingerprint, "phase": "prepared"]
                        try JSONSerialization.data(withJSONObject: seal, options: [.sortedKeys])
                            .write(to: managerFile.appendingPathExtension("activation-v1.json"), options: .atomic)
                    }
                }
                if managerScenario == "recovery-files-pointer" {
                    let marker = managerFile.appendingPathExtension("qa-recovery-file-pointer-used")
                    if !FileManager.default.fileExists(atPath: marker.path) {
                        try Data("damaged QA pointer after real file export; retain original bytes".utf8)
                            .write(to: managerFile.appendingPathExtension("active-v1.json"), options: .atomic)
                        try Data("injected-once".utf8).write(to: marker, options: .atomic)
                    }
                }
                backupArchiveURL = archive
            }
            managerURL = managerFile
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("entry-qa-" + session.uuidString + ".store")
            let save = try SaveProtection.open(base: url)
            let store = save.container
            let context = store.mainContext
            if !["empty", "creation-failure"].contains(scenario), try context.fetchCount(FetchDescriptor<CareerPlayer>()) == 0 {
                for role in PlayerRole.allCases {
                    var draft = PlayerDraft(); draft.schoolID = schools[0].id; draft.role = role
                    draft.name = role == .batter ? "EntryBat" : "EntryPitch"
                    _ = try CareerStore.create(draft, schools: schools, in: context)
                    if scenario == "restore", role == .batter {
                        let backup = try SaveArchiveStore.export(container: store)
                        try backup.write(to: url.appendingPathExtension("qa-backup"), options: .atomic)
                    }
                }
                if scenario == "unrated" {
                    for profile in try context.fetch(FetchDescriptor<PlayerAbilities>()) { context.delete(profile) }
                    try context.save()
                }
                if scenario == "detail-zero" {
                    for player in try context.fetch(FetchDescriptor<CareerPlayer>()) where player.role == .batter {
                        player.contact = 0; player.power = 0; player.discipline = 0
                        player.speed = 0; player.defense = 0; player.arm = 0
                        try PlayerAbilityStore.profile(playerID: player.id, in: context)?.mental = 0
                    }
                    try context.save()
                }
                if scenario == "retired", let player = try context.fetch(FetchDescriptor<CareerPlayer>()).first {
                    var life = try player.lifecycle
                    life.retirement = CareerRetirement(date: player.gameDate, age: 20, reason: "voluntary", affiliation: player.displaySchoolName,
                                                       games: 0, line: MatchLine(), finalValues: [:], finalPitches: [:])
                    player.lifecycleData = try JSONEncoder().encode(life); try context.save()
                }
            }
            protection = save; container = store
        } catch { self.error = error.localizedDescription }
    }
}
#endif

struct AppEntryLoadingView: View {
    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                EntryBrand(width: geometry.size.width, proportion: 0.76)
                Spacer()
                Text("커리어 불러오는 중").font(ManagementPixelFont.readable(.sectionTitle))
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height * 0.2)
                    .accessibilityIdentifier("entryLoadingStatus")
            }.background(alignment: .top) { EntryBackdrop() }
        }.background(EntryPalette.canvas).foregroundStyle(EntryPalette.ink).preferredColorScheme(.dark)
    }
}

enum EntryPalette {
    static let canvas = Color(hex: 0x0c2933)
    static let panel = Color(hex: 0x10394b)
    static let ink = Color(hex: 0xfff4d5)
    static let gold = Color(hex: 0xffda87)
    static let muted = Color(hex: 0xbcd3db)
    static let border = Color(hex: 0x718e96)
    static let selected = Color(hex: 0x175043)
}

struct EntryBackdrop: View {
    var body: some View {
        Image("EntryLocker").resizable().interpolation(.none).scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct EntryBrand: View {
    let width: CGFloat
    var proportion: CGFloat = 0.70
    var body: some View {
        Image("EntryTitle").resizable().interpolation(.none).scaledToFit()
            .frame(width: width * proportion, height: width * proportion * 2 / 3)
            .frame(width: width, height: width * 0.28).clipped()
            .accessibilityLabel("베이스볼 로드")
    }
}

private struct EntryOverallLabel: View {
    let overall: PlayerEntryOverall
    private var rated: Bool { if case .rated = overall { return true }; return false }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { label; value }.fixedSize()
            VStack(spacing: 6) { label; value }
        }
        .padding(5)
        .foregroundStyle(rated ? EntryWoodPalette.name : EntryWoodPalette.muted)
    }
    private var label: some View { Text("OVR").font(ManagementPixelFont.readable(.label)) }
    private var value: some View {
        Text(overall.text).font(ManagementPixelFont.readable(rated ? .metric : .label))
            .fixedSize(horizontal: false, vertical: true)
    }
}

private enum EntryArt {
    static let roles: [UIImage] = {
        guard let source = UIImage(named: "EntryRoles")?.cgImage else { return [] }
        return (0...1).compactMap { column in
            source.cropping(to: CGRect(x: column * source.width / 2, y: 0,
                                      width: source.width / 2, height: source.height / 2)).map { UIImage(cgImage: $0) }
        }
    }()
    static func role(manager: Bool) -> UIImage? { roles.count == 2 ? roles[manager ? 1 : 0] : nil }
}
