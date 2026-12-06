import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

private struct ManagerBackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Manager archives switch the complete active generation; player saves use their separate existing settings.
@MainActor struct ManagerBackupView: View {
    private enum Preview {
        case backup(ManagerBackupCandidate)
        case recovery(ManagerRecoveryCandidate)

        var summary: ManagerBackupSummary {
            switch self { case .backup(let value): value.summary; case .recovery(let value): value.summary }
        }
        var isUndo: Bool { if case .backup(let value) = self { return value.isUndo }; return false }
        var isRecovery: Bool { if case .recovery = self { return true }; return false }
        var title: String { isRecovery ? "복구할 저장 확인" : isUndo ? "되돌릴 저장 확인" : "가져온 백업 확인" }
        var reviewTitle: String { isRecovery ? "이 사본 전체로 복구" : isUndo ? "이 저장으로 되돌리기" : "이 백업 전체로 복원" }
        var reviewIdentifier: String { isRecovery ? "managerBackupReviewRecovery" : isUndo ? "managerBackupReviewUndo" : "managerBackupReviewRestore" }
        var confirmTitle: String { isRecovery ? "복구 확정" : isUndo ? "되돌리기 확정" : "전체 복원 확정" }
        var confirmIdentifier: String { isRecovery ? "managerBackupConfirmRecovery" : isUndo ? "managerBackupConfirmUndo" : "managerBackupConfirmRestore" }
    }

    let baseURL: URL
    var backupWrite: ManagerBackupStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupPointerWrite: ManagerBackupStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupImportData: (() throws -> Data)?
    var backupExport: ((Data) throws -> Void)?
    let onRestored: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var current: ManagerBackupSummary?
    @State private var checkedCurrent = false
    @State private var undo: ManagerBackupSummary?
    @State private var candidate: Preview?
    @State private var recovery: ManagerRecoveryInventory?
    @State private var showingRecovery = false
    @State private var selectedRecoveryID: String?
    @State private var fileProof: [String: String]?
    @State private var document: ManagerBackupDocument?
    @State private var importing = false
    @State private var exporting = false
    @State private var confirming = false
    @State private var working: String?
    @State private var failure: String?
    @State private var message: String?
    @State private var qaEvents: [String] = []

    private var service: ManagerBackupStore { ManagerBackupStore(profileURL: baseURL, write: backupWrite, pointerWrite: backupPointerWrite) }
    private var idle: Bool { working == nil && !importing && !exporting && !confirming }

    var body: some View {
        GeometryReader { viewport in
            VStack(spacing: 0) {
                header
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        instructions
                        if let working {
                            HStack(spacing: 12) { ProgressView(); Text(working).managementFont(.body) }
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
                                .accessibilityIdentifier("managerBackupWorking")
                        }
                        if let failure {
                            Text(failure).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
                                .accessibilityIdentifier("managerBackupError")
                        }
                        if let message {
                            Text(message).managementFont(.body).fixedSize(horizontal: false, vertical: true)
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
                                .accessibilityIdentifier("managerBackupStatus")
                        }
                        if qaHooksAllowed, let fileProof {
                            Text("파일 처리 확인").managementFont(.helper)
                                .accessibilityIdentifier("managerBackupFileProof").accessibilityValue(json(fileProof))
                        }
                        if let current { summary(current, title: "현재 감독 저장", prefix: "managerBackupCurrent") }
                        else if checkedCurrent {
                            Text("현재 활성 감독 저장을 확인할 수 없습니다. 복구 사본을 확인하거나 외부 백업을 가져올 수 있습니다.")
                                .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
                                .accessibilityIdentifier("managerBackupCurrentUnknown")
                        }
                        else { ProgressView("현재 감독 저장 확인 중").padding(12) }
                        if let candidate { preview(candidate) }
                        else {
                            actions
                            if showingRecovery, let recovery { recoveryList(recovery) }
                        }
                    }.padding(viewport.size.width < 350 ? 12 : 16)
                        .frame(width: viewport.size.width, alignment: .leading)
                }.frame(width: viewport.size.width).accessibilityIdentifier("managerBackupScroll")
            }.frame(width: viewport.size.width, height: viewport.size.height)
        }
        .background(alignment: .top) { EntryBackdrop() }
        .background(EntryPalette.canvas)
        .foregroundStyle(EntryPalette.ink).tint(EntryPalette.gold).preferredColorScheme(.dark)
        .interactiveDismissDisabled(working != nil || candidate != nil || importing || exporting || confirming)
        .task { reload() }
        .onChange(of: exporting) { _, value in recordQAEvent("exporting=" + String(value)) }
        .onChange(of: importing) { _, value in recordQAEvent("importing=" + String(value)) }
        .background {
            Color.clear
                .fileExporter(isPresented: $exporting, document: document, contentTypes: [.json],
                              defaultFilename: "BM-manager-backup.json", onCompletion: { exported($0) },
                              onCancellation: {
                    recordQAEvent("export.cancel")
                    exporting = false; document = nil
                    message = "내보내기를 취소했습니다. 감독 저장은 그대로입니다."
                })
        }
        .background {
            Color.clear
                .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data], allowsMultipleSelection: false,
                              onCompletion: { imported($0) },
                              onCancellation: {
                    recordQAEvent("import.cancel")
                    importing = false
                    message = "파일 선택을 취소했습니다. 감독 저장은 그대로입니다."
                })
        }
        .managementAlert(candidate?.isRecovery == true ? "선택한 사본으로 복구할까요?" : candidate?.isUndo == true ? "복원 전 저장으로 되돌릴까요?" : "감독 저장 전체를 복원할까요?",
                         isPresented: $confirming, kind: .confirmation, identifier: "managerBackupConfirmation") {
            Button(candidate?.confirmTitle ?? "전체 복원 확정", action: commit)
                .disabled(working != nil)
                .accessibilityIdentifier(candidate?.confirmIdentifier ?? "managerBackupConfirmRestore")
            Button("취소", role: .cancel) { }
                .accessibilityIdentifier("managerBackupCancelConfirmation")
        } message: {
            Text(confirmationMessage)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("감독 저장·백업").managementFont(.screenTitle).foregroundStyle(EntryPalette.gold)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerBackupHeading")
                .accessibilityValue(qaValue(json(["events": qaEvents.joined(separator: "|"),
                    "exporting": String(exporting), "importing": String(importing), "confirming": String(confirming),
                    "working": working ?? "", "recovery": String(showingRecovery)])))
            Button("닫기", action: close).buttonStyle(ManagementButtonStyle(variant: .secondary))
                .disabled(!idle).accessibilityIdentifier("managerBackupClose")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("감독 전체를 한 묶음으로 보관합니다").managementFont(.sectionTitle).foregroundStyle(EntryPalette.gold)
            Text("최대 2명의 감독과 연결된 운영 기록을 함께 내보내고 복원합니다. 선수 저장은 기존 선수 설정에서 관리합니다.")
                .managementFont(.body)
            Text("가져올 파일을 검증하고 내용을 확인한 뒤 전체 복원을 확정합니다. 현재 감독과 합치지 않으며 원래 저장은 사본으로 남습니다.")
                .managementFont(.helper)
            Text("JSON 형식의 감독 백업을 지원합니다.").managementFont(.helper)
        }.fixedSize(horizontal: false, vertical: true).padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button("감독 전체 내보내기", action: exportBackup)
                .buttonStyle(ManagementButtonStyle()).disabled(!idle || (current?.profileCount ?? 0) == 0)
                .accessibilityIdentifier("managerBackupExport")
            Button("감독 백업 가져오기", action: chooseImport)
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                .accessibilityIdentifier("managerBackupImport")
            Button("복구 사본 확인", action: openRecovery)
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                .accessibilityIdentifier("managerRecoveryOpen")
            if undo != nil {
                Button("복원 전 저장으로 되돌리기", action: prepareUndo)
                    .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                    .accessibilityIdentifier("managerBackupUndo")
                Text("이전 저장의 내용을 먼저 확인한 뒤 되돌립니다. 되돌릴 때도 현재 저장 사본을 남깁니다.")
                    .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            }
            Button("현재 저장 다시 확인", action: reload)
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                .accessibilityIdentifier("managerBackupReload")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
    }

    private var currentDescription: String {
        current.map { "현재 \($0.profileCount)명" } ?? "현재 활성 저장 확인 불가"
    }

    private var confirmationMessage: String {
        guard let candidate else { return "복원할 저장을 다시 확인해 주세요." }
        let comparison = currentDescription + " → 복원 \(candidate.summary.profileCount)명"
        if candidate.isRecovery {
            return comparison + "\n선택한 사본 전체를 새 저장으로 연결합니다. 원문과 다른 사본은 삭제하지 않습니다. 선수 저장은 바뀌지 않습니다."
        }
        return comparison + "\n선수 저장은 바뀌지 않습니다. 현재 감독 저장 사본을 남기고 확인한 전체 저장으로 전환합니다."
    }

    private func preview(_ candidate: Preview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(candidate.title).managementFont(.sectionTitle).foregroundStyle(EntryPalette.gold)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerBackupPreview")
                .accessibilityValue(qaValue(candidateValues(candidate)))
            Text(currentDescription + " → 복원 \(candidate.summary.profileCount)명")
                .managementFont(.body).accessibilityIdentifier("managerBackupComparison")
            Text("확정하면 아래 감독 전체가 활성 저장이 됩니다. 현재 명단에 없는 감독을 더하거나 병합하지 않습니다.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            summary(candidate.summary, title: "확인한 감독", prefix: "managerBackupPreview")
            Button(candidate.reviewTitle) { confirming = true }
                .buttonStyle(ManagementButtonStyle()).disabled(!idle)
                .accessibilityIdentifier(candidate.reviewIdentifier)
            Button("검증 취소", action: cancelPreview)
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                .accessibilityIdentifier("managerBackupCancelPreview")
            Button("현재 저장 다시 확인", action: reload)
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                .accessibilityIdentifier("managerBackupReload")
            Button("준비 자료를 남기고 복구 사본 확인", action: leavePreviewForRecovery)
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                .accessibilityIdentifier("managerRecoveryKeepPrepared")
            Text("이 동작은 현재 저장을 바꾸지 않고 다른 복구 사본을 확인합니다.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
    }

    private func recoveryList(_ inventory: ManagerRecoveryInventory) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("복구 사본 선택").managementFont(.sectionTitle).foregroundStyle(EntryPalette.gold)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerRecoveryInventory")
                .accessibilityValue(qaValue(inventoryValues(inventory)))
            Text(inventory.reason).managementFont(.body).fixedSize(horizontal: false, vertical: true)
            Text("아래 사본은 검증된 내용입니다. 나열 순서나 저장 위치만으로 현재 활성 저장 또는 최신 기록을 뜻하지 않습니다. 사용할 사본을 직접 선택해 주세요.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            if inventory.sources.isEmpty {
                Text("검증된 내부 복구 사본이 없습니다. 외부 감독 백업 파일을 가져올 수 있습니다.")
                    .managementFont(.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("managerRecoveryEmpty")
            }
            ForEach(inventory.sources, id: \.id) { source in recoverySource(source) }
            Button("선택한 사본 내용 확인", action: prepareRecovery)
                .buttonStyle(ManagementButtonStyle()).disabled(!idle || selectedRecoveryID == nil)
                .accessibilityIdentifier("managerRecoveryPrepare")
            Button("사본 목록 닫기") { showingRecovery = false; selectedRecoveryID = nil }
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                .accessibilityIdentifier("managerRecoveryCloseList")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
    }

    private func recoverySource(_ source: ManagerRecoverySource) -> some View {
        let selected = source.id == selectedRecoveryID
        return VStack(alignment: .leading, spacing: 10) {
            Button { selectedRecoveryID = source.id } label: {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(sourceKind(source.kind)).managementFont(.sectionTitle).foregroundStyle(EntryPalette.gold)
                        Text(source.label).managementFont(.body)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: selected ? "checkmark.square.fill" : "square").accessibilityHidden(true)
                }.fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(!idle)
                .accessibilityIdentifier("managerRecoverySource-" + source.id)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityLabel(sourceKind(source.kind) + ", " + source.label + ", " + sourceDescription(source.summary))
                .accessibilityValue(qaValue(sourceValues(source, selected: selected)))
            summary(source.summary, title: "사본의 감독", prefix: "managerRecovery-" + source.id)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? EntryPalette.selected : EntryPalette.panel)
            .overlay(Rectangle().strokeBorder(selected ? EntryPalette.gold : EntryPalette.border, lineWidth: selected ? 2 : 1))
    }

    private func sourceKind(_ kind: ManagerRecoverySourceKind) -> String {
        switch kind {
        case .generation: "전환 준비 자료"
        case .preserved: "보존 사본"
        case .legacy: "이전 저장 위치"
        case .interruptedRecovery: "중단된 복구 · 명시 재개"
        }
    }

    private func sourceDescription(_ summary: ManagerBackupSummary) -> String {
        if summary.careers.isEmpty { return "보관된 감독 없음" }
        return summary.careers.map { career in
            let club = ClubIdentity.resolve(teamID: career.teamID)?.name ?? "구단 확인 필요"
            let active = matchText(career)
            return "\(career.name), \(club), 진행일 \(career.gameDate), \(active), 완료 기록 \(career.completedMatchCount)경기"
        }.joined(separator: ". ")
    }

    private func matchText(_ career: ManagerBackupCareerSummary) -> String {
        guard let match = career.activeMatchSummary else { return "진행 중 경기 없음" }
        let side = match.half.isMultiple(of: 2) ? "초" : "말"
        return "재개 \(match.half / 2 + 1)회\(side) · 원정 \(match.awayScore) : 홈 \(match.homeScore)"
    }

    private func summary(_ summary: ManagerBackupSummary, title: String, prefix: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title + " · \(summary.profileCount)명").managementFont(.sectionTitle).foregroundStyle(EntryPalette.gold)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier(prefix + "Summary")
            if summary.careers.isEmpty { Text("보관된 감독이 없습니다").managementFont(.body) }
            ForEach(summary.careers, id: \.id) { career in careerSummary(career, prefix: prefix) }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
    }

    private func careerSummary(_ career: ManagerBackupCareerSummary, prefix: String) -> some View {
        let club = ClubIdentity.resolve(teamID: career.teamID)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            if let club { ClubBadge(name: club.name, size: 44) }
            VStack(alignment: .leading, spacing: 8) {
                Text(career.name).managementFont(.sectionTitle)
                Text(club?.name ?? "구단 확인 필요").managementFont(.body)
                Text("진행일 · " + career.gameDate).managementFont(.label)
                Text(connectionText(career.connectionState)).managementFont(.helper)
                Text(matchText(career)).managementFont(.body)
                Text("완료 기록 \(career.completedMatchCount)경기").managementFont(.body)
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(Rectangle().strokeBorder(EntryPalette.border, lineWidth: 1))
            .accessibilityElement(children: .combine).accessibilityIdentifier(prefix + "Career-" + career.id.uuidString)
            .accessibilityValue(qaValue(careerValues(career)))
    }

    private func reload() {
        guard idle else { return }
        checkedCurrent = false
        defer { checkedCurrent = true }
        failure = nil; message = nil; current = nil; undo = nil
        do { current = try service.currentSummary() }
        catch { failure = "현재 감독 저장 조회 실패\n" + friendlyError(error) }
        do {
            if current != nil { undo = try service.undoSummary() }
            if showingRecovery {
                recovery = try service.recoveryInventory()
                if recovery?.blocked == true { current = nil; undo = nil }
                if let selectedRecoveryID, recovery?.sources.contains(where: { $0.id == selectedRecoveryID }) != true {
                    self.selectedRecoveryID = nil
                }
            }
        } catch { failure = "복구 사본 조회 실패\n" + friendlyError(error) }
    }

    private func openRecovery() {
        guard idle, candidate == nil else { return }
        recordQAEvent("recovery.open")
        working = "복구 사본 확인 중"; failure = nil; message = nil
        selectedRecoveryID = nil; current = nil; undo = nil; checkedCurrent = false
        Task { @MainActor in
            await Task.yield()
            defer { working = nil; checkedCurrent = true }
            do { current = try service.currentSummary() }
            catch { failure = "현재 감독 저장 조회 실패\n" + friendlyError(error) }
            do {
                let inventory = try service.recoveryInventory()
                recovery = inventory; showingRecovery = true
                if inventory.blocked { current = nil; undo = nil }
                else if current != nil { undo = try service.undoSummary() }
            } catch { failure = "복구 사본 조회 실패\n" + friendlyError(error) }
        }
    }

    private func leavePreviewForRecovery() {
        guard idle, candidate != nil else { return }
        candidate = nil
        showingRecovery = false
        openRecovery()
    }

    private func prepareRecovery() {
        guard idle, candidate == nil, let selectedRecoveryID else { return }
        working = "선택한 복구 사본 검증 중"; failure = nil; message = nil
        Task { @MainActor in
            await Task.yield()
            defer { working = nil }
            do { candidate = .recovery(try service.prepareRecovery(sourceID: selectedRecoveryID)) }
            catch { failure = "선택한 사본 검증 실패\n" + friendlyError(error) }
        }
    }

    private func exportBackup() {
        guard idle, candidate == nil else { return }
        recordQAEvent("export.request")
        working = "감독 백업 만드는 중"; failure = nil; message = nil; document = nil; fileProof = nil
        Task { @MainActor in
            await Task.yield()
            defer { working = nil }
            do {
                let data = try service.exportData()
                if let backupExport, qaHooksAllowed {
                    try backupExport(data)
                    recordFileProof(data, operation: "export", filename: "", systemPicker: false, hashSource: "injected-payload")
                    message = "감독 백업을 내보냈습니다. 현재 저장은 그대로입니다."
                }
                else { document = ManagerBackupDocument(data: data); exporting = true }
            } catch { failure = "감독 백업 내보내기 실패\n" + friendlyError(error) }
        }
    }

    private func chooseImport() {
        guard idle, candidate == nil else { return }
        recordQAEvent("import.request")
        failure = nil; message = nil; fileProof = nil; document = nil
        showingRecovery = false; selectedRecoveryID = nil
        if let backupImportData, qaHooksAllowed { prepareImport({ try backupImportData() }, filename: "", systemPicker: false) }
        else { importing = true }
    }

    private func imported(_ result: Result<[URL], Error>) {
        recordQAEvent("import.result")
        importing = false
        do {
            let urls = try result.get()
            guard urls.count == 1, let url = urls.first else { throw CocoaError(.fileReadUnknown) }
            prepareImport({
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   bytes > ManagerBackupStore.maximumArchiveBytes { throw ManagerBackupError.invalidArchive }
                return try Data(contentsOf: url, options: .mappedIfSafe)
            }, filename: url.lastPathComponent, systemPicker: true)
        } catch {
            if isCancelled(error) { message = "파일 선택을 취소했습니다. 감독 저장은 그대로입니다." }
            else { failure = "감독 백업 파일 읽기 실패\n" + friendlyError(error) }
        }
    }

    private func prepareImport(_ data: @escaping () throws -> Data, filename: String, systemPicker: Bool) {
        guard working == nil, candidate == nil else { return }
        working = "감독 백업 검증 중"; failure = nil; message = nil
        Task { @MainActor in
            await Task.yield()
            defer { working = nil }
            do {
                let bytes = try data()
                recordFileProof(bytes, operation: "import", filename: filename, systemPicker: systemPicker,
                                hashSource: systemPicker ? "selected-file" : "injected-payload")
                do { candidate = .backup(try service.prepareImport(bytes)) }
                catch {
                    let originalError = error
                    guard let inventory = try? service.recoveryInventory(), inventory.blocked else { throw originalError }
                    recovery = inventory; current = nil; undo = nil
                    candidate = .recovery(try service.prepareRecoveryImport(bytes))
                }
            }
            catch { failure = "감독 백업 검증 실패\n" + friendlyError(error) }
        }
    }

    private func prepareUndo() {
        guard idle, candidate == nil else { return }
        working = "복원 전 저장 검증 중"; failure = nil; message = nil
        Task { @MainActor in
            await Task.yield()
            defer { working = nil }
            do { candidate = .backup(try service.prepareUndo()) }
            catch { failure = "복원 전 저장 검증 실패\n" + friendlyError(error) }
        }
    }

    private func commit() {
        guard working == nil, let candidate else { return }
        working = candidate.isRecovery ? "선택한 사본으로 복구 중" : candidate.isUndo ? "복원 전 저장으로 전환 중" : "검증한 감독 저장으로 전환 중"
        failure = nil; message = nil
        Task { @MainActor in
            await Task.yield()
            defer { working = nil }
            do {
                switch candidate {
                case .backup(let value): _ = try service.commit(value)
                case .recovery(let value): _ = try service.commitRecovery(value)
                }
                self.candidate = nil
                onRestored(); dismiss()
            } catch {
                failure = (candidate.isRecovery ? "선택한 사본 복구 실패\n" : candidate.isUndo ? "복원 전 저장으로 되돌리기 실패\n" : "감독 전체 복원 실패\n") + friendlyError(error)
            }
        }
    }

    private func cancelPreview() {
        guard idle, let candidate else { return }
        do {
            switch candidate {
            case .backup(let value): try service.discard(value)
            case .recovery(let value): try service.discardRecovery(value)
            }
            self.candidate = nil; failure = nil; message = "검증을 취소했습니다. 활성 저장 전환은 요청하지 않았습니다."
        }
        catch { failure = "검증 자료 정리 실패\n" + friendlyError(error) }
    }

    private func close() {
        guard idle else { return }
        if candidate != nil { cancelPreview() }
        if candidate == nil { dismiss() }
    }

    private func exported(_ result: Result<URL, Error>) {
        recordQAEvent("export.result")
        exporting = false; document = nil
        switch result {
        case .success(let url):
            recordExportedFile(url)
            message = "감독 백업을 내보냈습니다. 현재 저장은 그대로입니다."
        case .failure(let error):
            if isCancelled(error) { message = "내보내기를 취소했습니다. 감독 저장은 그대로입니다." }
            else { failure = "감독 백업 파일 내보내기 실패\n" + friendlyError(error) }
        }
    }

    private func connectionText(_ state: ManagerBackupConnectionState) -> String {
        switch state {
        case .unconnected: "운영 기록 연결 전"
        case .initializing: "운영 기록 연결 준비 중"
        case .connected: "운영 기록 연결됨"
        case .legacyWorld: "기존 운영 기록 연결됨"
        }
    }

    private func friendlyError(_ error: Error) -> String {
        if let error = error as? CocoaError {
            switch error.code {
            case .fileReadNoPermission: return "파일을 읽을 권한이 없습니다."
            case .fileWriteNoPermission: return "파일을 저장할 권한이 없습니다."
            case .fileWriteOutOfSpace: return "파일을 저장할 공간이 부족합니다."
            case .fileReadNoSuchFile: return "선택한 파일을 찾을 수 없습니다."
            default: return "파일을 읽거나 저장하지 못했습니다."
            }
        }
        return (error as? LocalizedError)?.errorDescription ?? "감독 저장 자료를 처리하지 못했습니다."
    }

    private func isCancelled(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError
    }

    private var qaHooksAllowed: Bool {
        #if DEBUG
        Bundle.main.bundleIdentifier == "dev.bm.career.performanceqa" && ProcessInfo.processInfo.arguments.contains("-app-entry-verification")
        #else
        false
        #endif
    }
    private func recordQAEvent(_ event: String) {
        guard qaHooksAllowed else { return }
        qaEvents.append(event)
        if qaEvents.count > 32 { qaEvents.removeFirst(qaEvents.count - 32) }
    }
    private func qaValue(_ value: String) -> String { qaHooksAllowed ? value : "" }
    private func candidateValues(_ candidate: Preview) -> String {
        var values: [String: String] = [:]
        switch candidate {
        case .backup(let value):
            values["operationID"] = value.operationID.uuidString
            values["digest"] = value.archiveDigest
            values["currentFingerprint"] = value.currentFingerprint
        case .recovery(let value):
            values["operationID"] = value.operationID.uuidString
            values["digest"] = value.archiveDigest
            values["currentFingerprint"] = value.currentFingerprint
            values["recovery"] = "true"
            values["sourceID"] = value.sourceID
        }
        values["undo"] = String(candidate.isUndo)
        values["count"] = String(candidate.summary.profileCount)
        return json(values)
    }
    private func inventoryValues(_ inventory: ManagerRecoveryInventory) -> String {
        var values: [String: String] = [:]
        values["blocked"] = String(inventory.blocked)
        values["reason"] = inventory.reason
        values["sourceCount"] = String(inventory.sources.count)
        return json(values)
    }
    private func sourceValues(_ source: ManagerRecoverySource, selected: Bool) -> String {
        var values: [String: String] = [:]
        values["sourceID"] = source.id
        values["kind"] = source.kind.rawValue
        values["fingerprint"] = source.fingerprint
        values["selected"] = String(selected)
        values["count"] = String(source.summary.profileCount)
        values["careers"] = "[" + source.summary.careers.map { careerValues($0) }.joined(separator: ",") + "]"
        return json(values)
    }
    private func recordFileProof(_ data: Data, operation: String, filename: String, systemPicker: Bool, hashSource: String) {
        guard qaHooksAllowed else { return }
        var values: [String: String] = [:]
        values["operation"] = operation
        values["filename"] = filename
        values["sha256"] = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        values["usedSystemPicker"] = String(systemPicker)
        values["hashSource"] = hashSource
        values["outcome"] = systemPicker ? (operation == "import" ? "file-read-complete" : "export-complete") : "injected-complete"
        fileProof = values
    }
    private func recordExportedFile(_ url: URL) {
        guard qaHooksAllowed else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            if let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
               bytes > ManagerBackupStore.maximumArchiveBytes { throw ManagerBackupError.invalidArchive }
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            recordFileProof(data, operation: "export", filename: url.lastPathComponent, systemPicker: true, hashSource: "exported-file")
        } catch {
            fileProof = ["operation": "export", "filename": url.lastPathComponent, "sha256": "",
                         "usedSystemPicker": "true", "hashSource": "exported-file", "outcome": "proof-read-failed"]
        }
    }
    private func careerValues(_ career: ManagerBackupCareerSummary) -> String {
        var values: [String: String] = [:]
        values["id"] = career.id.uuidString
        values["teamID"] = career.teamID
        values["name"] = career.name
        values["gameDate"] = career.gameDate
        values["activeFixtureID"] = career.activeMatchFixtureID?.uuidString ?? ""
        values["activeHalf"] = career.activeMatchSummary.map { String($0.half) } ?? ""
        values["activeAwayScore"] = career.activeMatchSummary.map { String($0.awayScore) } ?? ""
        values["activeHomeScore"] = career.activeMatchSummary.map { String($0.homeScore) } ?? ""
        values["completed"] = String(career.completedMatchCount)
        values["revision"] = career.worldRevision.map(String.init) ?? ""
        return json(values)
    }
    private func json(_ values: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
