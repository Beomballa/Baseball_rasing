import SwiftUI

/// Reuses the approved locker roster. Season operations belong to the later manager main screen.
struct ManagerEntryView: View {
    var storeURL: URL?
    var write: ManagerCareerStore.Write = { try $0.write(to: $1, options: .atomic) }
    var worldWrite: ManagerWorldStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupWrite: ManagerBackupStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupPointerWrite: ManagerBackupStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupImportData: (() throws -> Data)?
    var backupExport: ((Data) throws -> Void)?
    let onExit: () -> Void
    @State private var store: ManagerCareerStore?
    @State private var rows: [ManagerCareer] = []
    @State private var failure: String?
    @State private var selectedID: UUID?
    @State private var creation: Creation?
    @State private var opened: ManagerCareer?
    @State private var backup: Backup?
    @State private var worldDateErrors = Set<UUID>()
    @State private var activeTeams: [UUID: String] = [:]
    @Environment(\.dynamicTypeSize) private var typeSize
    @AccessibilityFocusState private var focused: String?

    private struct Creation: Identifiable {
        let id = UUID()
        let store: ManagerCareerStore
    }

    private struct Backup: Identifiable {
        let id = UUID()
        let baseURL: URL
    }

    private var selected: ManagerCareer? { rows.first { $0.id == selectedID } }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 0) {
                    EntryBrand(width: geometry.size.width)
                    Text("진행할 감독 선택").font(ManagementPixelFont.readable(.screenTitle))
                        .frame(maxWidth: .infinity).padding(.vertical, 12).background(Color(hex: 0x0d2c33))
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerRosterHeading")
                        .accessibilityFocused($focused, equals: "roster")
                    if let failure {
                        VStack(spacing: 16) {
                            Text("감독 명단을 확인할 수 없습니다").managementFont(.sectionTitle)
                                .accessibilityIdentifier("managerRosterFailure")
                            Text(failure).managementFont(.body)
                            Button("다시 확인", action: reload).buttonStyle(ManagementButtonStyle())
                                .accessibilityIdentifier("managerRetryRoster")
                        }.padding(20).background(EntryPalette.panel).padding(12)
                    } else if rows.isEmpty {
                        Text("진행 중인 감독이 없습니다").managementFont(.sectionTitle)
                            .multilineTextAlignment(.center).padding(24).background(EntryPalette.panel).padding(12)
                            .accessibilityIdentifier("managerEmptyRoster")
                    } else {
                        VStack(spacing: ManagementTheme.Space.compact) {
                            ForEach(rows) { career in card(career, width: geometry.size.width) }
                        }.padding(.horizontal, geometry.size.width < 350 ? 12 : 16).padding(.vertical, 16)
                    }
                    if failure == nil {
                        Button("새 감독 만들기") {
                            guard let store else { return }
                            creation = Creation(store: store)
                        }
                            .buttonStyle(ManagementButtonStyle(variant: .secondary))
                            .disabled(store == nil || rows.count >= ManagerCareerStore.capacity)
                            .accessibilityIdentifier("managerCreate").padding(10)
                        Text(rows.count >= ManagerCareerStore.capacity ? "감독 커리어 2개가 모두 있습니다. 기존 감독을 선택해 계속하세요." : "감독 커리어는 최대 2개까지 보관합니다.")
                            .managementFont(.helper).multilineTextAlignment(.center).padding(.horizontal, 12)
                            .accessibilityIdentifier("managerCapacity")
                    }
                    Button("감독 저장·백업", action: openBackup)
                        .buttonStyle(ManagementButtonStyle(variant: .secondary))
                        .accessibilityIdentifier("managerBackupOpen").padding(10)
                    Spacer(minLength: 20)
                    HStack(spacing: 8) {
                        Button("모드 선택", action: onExit)
                            .buttonStyle(ManagementButtonStyle(variant: .secondary)).accessibilityIdentifier("managerBackToModes")
                        Button(selected.map { $0.name + " 계속하기" } ?? "계속하기", action: continueCareer)
                            .buttonStyle(ManagementButtonStyle()).disabled(selected == nil || failure != nil)
                            .accessibilityIdentifier("managerContinue")
                    }.padding(10).background(Color(hex: 0x091f2b))
                }
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                .background(alignment: .top) { EntryBackdrop() }
            }.background(EntryPalette.canvas)
        }
        .foregroundStyle(EntryPalette.ink).tint(EntryPalette.gold).preferredColorScheme(.dark)
        .task { reload(); focused = "roster" }
        .sheet(item: $creation, onDismiss: reload) { request in
            ManagerCreationView(store: request.store) { id in selectedID = id; creation = nil }
        }
        .sheet(item: $backup, onDismiss: { reload(); focused = selectedID?.uuidString ?? "roster" }) { request in
            ManagerBackupView(baseURL: request.baseURL, backupWrite: backupWrite, backupPointerWrite: backupPointerWrite,
                              backupImportData: backupImportData, backupExport: backupExport, onRestored: restoredBackup)
        }
        .fullScreenCover(item: $opened, onDismiss: { reload(); focused = selectedID?.uuidString }) { career in
            if let store {
                ManagerHomeView(career: career, profileURL: store.url, write: worldWrite) { opened = nil }
            }
        }
    }

    private func card(_ career: ManagerCareer, width: CGFloat) -> some View {
        let chosen = career.id == selectedID
        let teamID = activeTeams[career.id] ?? career.teamID
        let club = ClubIdentity.resolve(teamID: teamID)
        return Button { selectedID = career.id } label: {
            HStack(alignment: .top, spacing: 12) {
                if let club {
                    Image(club.asset).resizable().interpolation(.none).scaledToFit()
                        .frame(width: typeSize.isAccessibilitySize ? 44 : 52, height: typeSize.isAccessibilitySize ? 44 : 52)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 4) {
                        Text(career.name).font(ManagementPixelFont.readable(.screenTitle)).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: chosen ? "checkmark.square.fill" : "square")
                            .foregroundStyle(EntryPalette.gold).accessibilityHidden(true)
                    }
                    Text("감독").font(ManagementPixelFont.readable(.label)).foregroundStyle(EntryPalette.gold)
                    Text(club?.name ?? teamID).font(ManagementPixelFont.readable(.body))
                    Text(worldDateErrors.contains(career.id) ? "운영일 조회 실패" : "진행일 · " + career.gameDate).font(ManagementPixelFont.readable(.label))
                        .foregroundStyle(EntryPalette.muted)
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(16).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(chosen ? EntryPalette.selected : EntryPalette.panel)
        .overlay(Rectangle().strokeBorder(chosen ? EntryPalette.gold : EntryPalette.border, lineWidth: chosen ? 2 : 1))
        .accessibilityLabel("\(career.name), 감독, \(club?.name ?? teamID), " + (worldDateErrors.contains(career.id) ? "운영일 조회 실패" : "진행일 \(career.gameDate)"))
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
        .accessibilityIdentifier("managerCareer-" + career.id.uuidString)
        .accessibilityFocused($focused, equals: career.id.uuidString)
    }

    private func reload() {
        do {
            let base = try storeURL ?? ManagerCareerStore.defaultURL()
            let active = try ManagerBackupStore.activeProfileURL(for: base)
            let current = ManagerCareerStore(url: active, write: write)
            let worlds = ManagerWorldStore(profileURL: current.url)
            worldDateErrors = []
            activeTeams = [:]
            rows = try current.load().map { raw in
                var career = raw
                do {
                    if let world = try worlds.load(for: raw) {
                        career.gameDate = world.gameDate
                        activeTeams[raw.id] = world.controlledClubID
                    }
                } catch { worldDateErrors.insert(raw.id) }
                return career
            }
            store = current; failure = nil
            if !rows.contains(where: { $0.id == selectedID }) { selectedID = nil }
        } catch { failure = error.localizedDescription; rows = []; selectedID = nil; store = nil }
    }

    private func openBackup() {
        do { backup = Backup(baseURL: try storeURL ?? ManagerCareerStore.defaultURL()) }
        catch { failure = "감독 백업을 열 수 없습니다." }
    }

    private func restoredBackup() {
        selectedID = nil; creation = nil; opened = nil; store = nil
        reload(); focused = "roster"
    }

    private func continueCareer() {
        guard let id = selectedID else { return }
        reload()
        guard let career = rows.first(where: { $0.id == id }), failure == nil else { return }
        focused = nil; opened = career
    }
}

private struct ManagerCreationView: View {
    let store: ManagerCareerStore
    let onCreated: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ManagerDraft()
    @State private var confirming = false
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var editingName: Bool
    private var valid: Bool {
        do { try ManagerCareerStore.validate(draft); return true }
        catch { return false }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("새 감독 만들기").managementFont(.screenTitle).accessibilityAddTraits(.isHeader)
                    Text("감독 이름").managementFont(.label)
                    TextField("가상 이름 · 1~12자", text: $draft.name).textFieldStyle(.roundedBorder)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().focused($editingName)
                        .accessibilityIdentifier("managerName")
                    Text("처음 맡을 구단 · 국내 1군").managementFont(.sectionTitle).accessibilityAddTraits(.isHeader)
                    ForEach(ManagerCareerStore.teamIDs, id: \.self) { id in
                        Button { draft.teamID = id } label: {
                            HStack(spacing: 12) {
                                if let club = ClubIdentity.resolve(teamID: id) {
                                    Image(club.asset).resizable().interpolation(.none).scaledToFit()
                                        .frame(width: 44, height: 44).accessibilityHidden(true)
                                    Text(club.name).frame(maxWidth: .infinity, alignment: .leading)
                                }
                                Image(systemName: draft.teamID == id ? "checkmark.square.fill" : "square").accessibilityHidden(true)
                            }.padding(8).frame(minHeight: 52).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).background(draft.teamID == id ? Color(hex: 0x175043) : EntryPalette.panel)
                        .accessibilityLabel(ClubIdentity.resolve(teamID: id)?.name ?? id)
                        .accessibilityAddTraits(draft.teamID == id ? [.isSelected] : [])
                        .accessibilityIdentifier("managerClub-" + id)
                    }
                    Text("시작일 2026-04-01")
                        .managementFont(.body).accessibilityIdentifier("managerInitialDate")
                    Text("확정하면 감독 커리어를 별도로 저장합니다. 선수 커리어와 진행일은 바뀌지 않습니다.")
                        .managementFont(.helper)
                    if let failure {
                        Text(failure).managementFont(.body).accessibilityIdentifier("managerCreationError")
                    }
                    Button("생성 내용 확인") { editingName = false; confirming = true }
                        .buttonStyle(ManagementButtonStyle()).disabled(!valid || saving)
                        .accessibilityIdentifier("managerReviewCreation")
                }.padding(16)
            }
            .background(EntryPalette.canvas).foregroundStyle(EntryPalette.ink)
            .accessibilityIdentifier("managerCreationScroll")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("닫기") { dismiss() }.disabled(saving).accessibilityIdentifier("managerCloseCreation")
                }
                ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("입력 완료") { editingName = false } }
            }
            .managementAlert("이 감독으로 시작할까요?", isPresented: $confirming, kind: .confirmation,
                             identifier: "managerCreationConfirmation") {
                Button("감독 생성 확정", action: create)
                Button("취소", role: .cancel) { }
            } message: {
                Text("\(draft.name.trimmingCharacters(in: .whitespacesAndNewlines)) · \(ClubIdentity.resolve(teamID: draft.teamID)?.name ?? "")\n시작일 2026-04-01")
            }
        }.tint(EntryPalette.gold).preferredColorScheme(.dark).interactiveDismissDisabled(saving)
    }

    private func create() {
        guard !saving else { return }
        saving = true; defer { saving = false }
        do { let career = try store.create(draft); onCreated(career.id) }
        catch { failure = error.localizedDescription }
    }
}
