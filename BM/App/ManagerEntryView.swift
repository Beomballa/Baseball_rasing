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
            VStack(spacing: 0) {
                entryHeader(width: geometry.size.width)
                ScrollView {
                    roster
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 16)
                        .padding(.top, min(78, geometry.size.width * 0.20))
                        .padding(.bottom, 14)
                        .frame(maxWidth: .infinity)
                        .background(alignment: .top) {
                            Image("EntryLocker").resizable().interpolation(.none).scaledToFit()
                                .frame(width: min(geometry.size.width, 552),
                                       height: min(geometry.size.width, 552) * 1494 / 1052)
                                .offset(y: -min(96, geometry.size.width * 0.24))
                                .accessibilityHidden(true).allowsHitTesting(false)
                        }
                        .clipped()
                }
                .accessibilityIdentifier("managerRosterScroll")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(EntryPalette.canvas)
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

    private func entryHeader(width: CGFloat) -> some View {
        let back = Button(action: onExit) {
            Label("모드 선택", systemImage: "chevron.left")
                .font(ManagementPixelFont.readable(.label))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: ManagementTheme.Control.hit, minHeight: ManagementTheme.Control.hit, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(EntryPalette.muted)
        .accessibilityIdentifier("managerBackToModes")
        let logoWidth = min(174, width * 0.43)
        let logo = Image("EntryTitle").resizable().interpolation(.none).scaledToFit()
            .frame(width: logoWidth, height: logoWidth * 2 / 3)
            .frame(height: 44).clipped()
            .accessibilityHidden(true)
        return Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 0) {
                    back
                    logo.frame(maxWidth: .infinity)
                }
            } else {
                ZStack {
                    logo
                    back.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(Color(hex: 0x0a262f))
        .overlay(alignment: .bottom) { Rectangle().fill(EntryPalette.border).frame(height: 1).accessibilityHidden(true) }
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 8) {
            rosterHeading
            if let failure {
                VStack(alignment: .leading, spacing: 12) {
                    Text("감독 명단을 확인할 수 없습니다").managementFont(.sectionTitle)
                        .accessibilityIdentifier("managerRosterFailure")
                    Text(failure).managementFont(.body)
                    Button("다시 확인", action: reload).buttonStyle(ManagementButtonStyle())
                        .accessibilityIdentifier("managerRetryRoster")
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).background(Color(hex: 0x0d2530))
            } else if rows.isEmpty {
                emptySlot
            } else {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, career in
                    card(career, slot: index + 1)
                }
                if rows.count < ManagerCareerStore.capacity { vacantSlot }
            }
            Button(action: openBackup) {
                HStack(spacing: 8) {
                    Image(systemName: "arrow.counterclockwise").accessibilityHidden(true)
                    Text("백업에서 복원").font(ManagementPixelFont.readable(.label))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").accessibilityHidden(true)
                }
                .foregroundStyle(EntryPalette.muted)
                .padding(.horizontal, 4)
                .frame(minHeight: ManagementTheme.Control.hit).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("managerBackupOpen")
            if failure == nil, let selected {
                Button(selected.name + " 계속하기", action: continueCareer)
                    .buttonStyle(ManagementButtonStyle())
                    .accessibilityIdentifier("managerContinue")
            }
        }
        .padding(12).background(Color(hex: 0x102e38))
        .overlay { Rectangle().strokeBorder(EntryPalette.border, lineWidth: 1).allowsHitTesting(false).accessibilityHidden(true) }
        .overlay(alignment: .top) { Rectangle().fill(EntryPalette.gold).frame(height: 2).allowsHitTesting(false).accessibilityHidden(true) }
    }

    private var rosterHeading: some View {
        let title = Text("진행할 감독 선택").font(ManagementPixelFont.readable(.sectionTitle))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerRosterHeading")
            .accessibilityFocused($focused, equals: "roster")
        let capacity = Text("슬롯 \(rows.count)/\(ManagerCareerStore.capacity)").font(ManagementPixelFont.readable(.label))
            .foregroundStyle(EntryPalette.gold)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8).padding(.vertical, 5).background(Color(hex: 0x0a262f))
            .overlay { Rectangle().strokeBorder(EntryPalette.border, lineWidth: 1).allowsHitTesting(false).accessibilityHidden(true) }
            .accessibilityLabel("감독 슬롯 \(rows.count)개 사용, 최대 \(ManagerCareerStore.capacity)개")
            .accessibilityIdentifier("managerCapacity")
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                title.fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                if failure == nil { capacity.fixedSize(horizontal: true, vertical: false) }
            }
            VStack(alignment: .leading, spacing: 6) {
                title
                if failure == nil { capacity }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var emptySlot: some View {
        VStack(spacing: 8) {
            Image(systemName: "person.crop.rectangle").font(.system(size: 30))
                .foregroundStyle(EntryPalette.gold).accessibilityHidden(true)
            Text("아직 등록된 감독이 없어요").font(ManagementPixelFont.readable(.body))
                .accessibilityIdentifier("managerEmptyRoster")
            Text("새 감독으로 첫 시즌을 시작하세요.").managementFont(.helper)
                .foregroundStyle(EntryPalette.muted)
            Button("새 감독 만들기", action: startCreation)
                .buttonStyle(ManagementButtonStyle())
                .disabled(store == nil)
                .accessibilityIdentifier("managerCreate")
        }
        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity).padding(12).background(Color(hex: 0x0d2530))
        .overlay { Rectangle().strokeBorder(EntryPalette.border, lineWidth: 1).allowsHitTesting(false).accessibilityHidden(true) }
    }

    private var vacantSlot: some View {
        Button(action: startCreation) {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.body.weight(.bold))
                    .foregroundStyle(EntryPalette.gold)
                    .frame(width: 30, height: 30).background(EntryPalette.canvas)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("슬롯 \(rows.count + 1) · 비어 있음").managementFont(.helper)
                        .foregroundStyle(EntryPalette.muted)
                    Text("새 감독 만들기").font(ManagementPixelFont.readable(.body))
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").foregroundStyle(EntryPalette.gold).accessibilityHidden(true)
            }
            .padding(8).frame(minHeight: ManagementTheme.Control.hit).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(Color(hex: 0x0d2932))
        .overlay { Rectangle().strokeBorder(EntryPalette.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3])).allowsHitTesting(false).accessibilityHidden(true) }
        .accessibilityLabel("새 감독 만들기")
        .accessibilityHint("비어 있는 감독 슬롯 \(rows.count + 1)")
        .accessibilityIdentifier("managerCreate")
    }

    private func startCreation() {
        guard failure == nil, let store, rows.count < ManagerCareerStore.capacity else { return }
        creation = Creation(store: store)
    }

    private func card(_ career: ManagerCareer, slot: Int) -> some View {
        let chosen = career.id == selectedID
        let teamID = activeTeams[career.id] ?? career.teamID
        let club = ClubIdentity.resolve(teamID: teamID)
        let date = worldDateErrors.contains(career.id) ? "운영일 조회 실패" : "진행일 \(career.gameDate)"
        return Button { selectedID = career.id } label: {
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            crest(club)
                            slotLabel(slot)
                            Spacer(minLength: 0)
                            selectionMark(chosen)
                        }
                        careerNameplate(career.name, clubName: club?.name ?? teamID)
                        if worldDateErrors.contains(career.id) {
                            Text(date).managementFont(.helper).foregroundStyle(EntryPalette.muted)
                        } else {
                            Text("진행일").managementFont(.helper).foregroundStyle(EntryPalette.muted)
                            Text(career.gameDate).managementFont(.helper).foregroundStyle(EntryPalette.muted)
                                .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(alignment: .top, spacing: 8) {
                        crest(club)
                        VStack(alignment: .leading, spacing: 3) {
                            slotLabel(slot)
                            careerNameplate(career.name, clubName: club?.name ?? teamID)
                            Text(date).managementFont(.helper).foregroundStyle(EntryPalette.muted)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        selectionMark(chosen)
                    }
                }
            }
            .padding(10).frame(minHeight: ManagementTheme.Control.hit, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(chosen ? Color(hex: 0x193b39) : Color(hex: 0x0d2530))
        .overlay { Rectangle().strokeBorder(chosen ? EntryPalette.gold : EntryPalette.border, lineWidth: 1).allowsHitTesting(false).accessibilityHidden(true) }
        .overlay(alignment: .leading) {
            if chosen { Rectangle().fill(EntryPalette.gold).frame(width: 3).allowsHitTesting(false).accessibilityHidden(true) }
        }
        .accessibilityLabel("\(career.name), 감독, \(club?.name ?? teamID), \(date)")
        .accessibilityAddTraits(chosen ? [.isSelected] : [])
        .accessibilityIdentifier("managerCareer-" + career.id.uuidString)
        .accessibilityFocused($focused, equals: career.id.uuidString)
    }

    @ViewBuilder private func crest(_ club: ClubIdentity?) -> some View {
        if let club {
            let size: CGFloat = typeSize.isAccessibilitySize ? 38 : 52
            Image(club.asset).resizable().interpolation(.none).scaledToFit()
                .padding(4).frame(width: size, height: size)
                .background(EntryPalette.canvas)
                .accessibilityHidden(true)
        }
    }

    private func slotLabel(_ number: Int) -> some View {
        Text("슬롯 \(number)").managementFont(.helper).foregroundStyle(EntryPalette.muted)
    }

    @ViewBuilder private func selectionMark(_ chosen: Bool) -> some View {
        if chosen { Image(systemName: "checkmark").foregroundStyle(EntryPalette.gold).accessibilityHidden(true) }
    }

    private func careerNameplate(_ name: String, clubName: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(ManagementPixelFont.readable(.sectionTitle)).foregroundStyle(EntryPalette.ink)
            Text(clubName).managementFont(.body).foregroundStyle(EntryPalette.ink)
        }
        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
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
