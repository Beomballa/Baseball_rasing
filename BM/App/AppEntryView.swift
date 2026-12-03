import SwiftUI
import SwiftData
import UIKit

/// Approved V282/V284 entry art. Selection is transient; career commands stay in the existing home.
struct AppEntryView: View {
    let schools: [School]
    var loadRows: @MainActor (ModelContext) throws -> [PlayerEntrySummary] = PlayerEntrySummary.load
    var saveCreatedPlayer: CalendarProgression.Save = { try $0.save() }
    var managerStoreURL: URL?
    var managerWrite: ManagerCareerStore.Write = { try $0.write(to: $1, options: .atomic) }
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showingPlayers = false
    @State private var showingManager = false
    @State private var rows: [PlayerEntrySummary] = []
    @State private var failure: String?
    @State private var selectedID: UUID?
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
                ScrollView {
                    VStack(spacing: 0) {
                        EntryBrand(width: geometry.size.width, proportion: showingPlayers ? 0.70 : 0.76)
                        if showingPlayers { roster(width: geometry.size.width, height: geometry.size.height) }
                        else { modes(width: geometry.size.width, height: geometry.size.height) }
                    }
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                    .background(alignment: .top) { EntryBackdrop() }
                }
                .background(EntryPalette.canvas)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("설정 · 저장") { showSettings = true }
                        .accessibilityIdentifier("entrySaveProtection")
                }
            }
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
            ManagerEntryView(storeURL: managerStoreURL, write: managerWrite) { showingManager = false }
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

    private func roster(width: CGFloat, height: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text("진행할 선수 선택").font(ManagementPixelFont.readable(.screenTitle))
                .frame(maxWidth: .infinity).padding(.vertical, 12).background(Color(hex: 0x0d2c33))
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("entryRosterHeading")
                .accessibilityFocused($focused, equals: "roster")
            if let failure {
                VStack(spacing: 18) {
                    Text("선수 명단을 확인할 수 없습니다").managementFont(.sectionTitle)
                        .accessibilityIdentifier("entryRosterFailure")
                    Text(failure).managementFont(.body)
                    Button("다시 확인", action: reload).buttonStyle(ManagementButtonStyle())
                        .accessibilityIdentifier("entryRetryRoster")
                }.padding(20).background(EntryPalette.panel).padding(12)
            } else if active.isEmpty {
                Text("진행 중인 선수가 없습니다").font(ManagementPixelFont.readable(.sectionTitle))
                    .multilineTextAlignment(.center).padding(24).background(EntryPalette.panel).padding(12)
                    .accessibilityIdentifier("entryEmptyRoster")
            } else {
                Spacer(minLength: width * 0.1)
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 12) {
                    ForEach(active) { row in entry(row, width: width) }
                }.padding(.horizontal, 4).padding(.bottom, 6)
            }
            if failure == nil {
                if active.count < PlayerRole.allCases.count {
                    Button("새 선수 만들기") { showCreation = true }
                        .buttonStyle(ManagementButtonStyle(variant: .secondary)).padding(10)
                        .accessibilityIdentifier("entryCreatePlayer")
                }
                if !retired.isEmpty {
                    DisclosureGroup {
                        ForEach(retired) { row in
                            Button("\(row.player.name) · \(row.player.role.label) · 기록 보기") { opened = .init(id: row.id) }
                                .buttonStyle(ManagementButtonStyle(variant: .secondary))
                                .accessibilityIdentifier("entryArchive-" + row.id.uuidString)
                        }
                    } label: {
                        Text("은퇴 선수 기록 · \(retired.count)명").accessibilityIdentifier("entryRetiredRecords")
                    }.padding(12).background(EntryPalette.panel)
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 8) {
                Button("모드 선택") { showingPlayers = false; selectedID = nil; focused = "player" }
                    .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("entryBackToModes")
                Button(selected.map { $0.player.name + " 계속하기" } ?? "계속하기") {
                    guard let selected else { return }
                    focused = nil; opened = .init(id: selected.id)
                }
                .buttonStyle(ManagementButtonStyle()).disabled(selected == nil || failure != nil)
                .accessibilityIdentifier("entryContinue")
            }.padding(10).background(Color(hex: 0x091f2b))
        }.frame(minHeight: max(width * 1.4978, height - width * 0.28), alignment: .top)
    }

    private func entry(_ row: PlayerEntrySummary, width: CGFloat) -> some View {
        let chosen = selectedID == row.id
        return Button { selectedID = row.id } label: {
            VStack(spacing: 12) {
                teamMark(row).frame(height: width * 0.32).padding(.top, 12)
                VStack(spacing: 8) {
                    HStack(alignment: .top, spacing: 4) {
                        Text(row.player.name).font(ManagementPixelFont.readable(.screenTitle)).frame(maxWidth: .infinity)
                        Image(systemName: chosen ? "checkmark.square.fill" : "square")
                            .foregroundStyle(EntryPalette.gold).accessibilityHidden(true)
                    }
                    Text(row.player.role.label + " · " + row.player.roleDetail)
                        .font(ManagementPixelFont.readable(.label)).foregroundStyle(EntryPalette.gold)
                    EntryOverallLabel(overall: row.overall)
                    Text(row.affiliation.name).font(ManagementPixelFont.readable(.body))
                    Text("진행일\n" + row.player.gameDate).font(ManagementPixelFont.readable(.label))
                        .foregroundStyle(Color(hex: 0xbcd3db))
                }
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6).padding(.vertical, 14)
                .frame(maxWidth: .infinity, minHeight: typeSize.isAccessibilitySize ? 300 : 214)
                .background(chosen ? Color(hex: 0x175043) : EntryPalette.panel)
                .overlay(Rectangle().strokeBorder(chosen ? EntryPalette.gold : Color(hex: 0xc7a668), lineWidth: chosen ? 4 : 2))
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(row.player.name), \(row.player.role.label), \(row.player.roleDetail), 오버롤 \(row.overall.text), \(row.affiliation.name), 진행일 \(row.player.gameDate)")
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
        .accessibilityIdentifier("entryPlayer-" + row.id.uuidString)
        .accessibilityFocused($focused, equals: row.id.uuidString)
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
        } catch { rows = []; failure = error.localizedDescription }
    }
}

#if DEBUG
/// Dedicated QA bundle and UUID store only; it cannot open the normal player's container.
struct AppEntryVerification: View {
    @State private var container: ModelContainer?
    @State private var protection: SaveProtection?
    @State private var creationFailureRemaining = true
    @State private var managerFailureRemaining = true
    @State private var managerURL: URL?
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
                }).modelContainer(protection?.container ?? container)
                    .environment(\.saveProtection, protection).id(protection?.generation)
            } else if let error { Text(error).accessibilityIdentifier("entryQAError") }
            else { AppEntryLoadingView() }
        }.task { if container == nil && error == nil { prepare() } }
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
        .foregroundStyle(rated ? Color(hex: 0x102737) : Color(hex: 0xd2e2e5))
        .background(rated ? EntryPalette.gold : Color.clear)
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
