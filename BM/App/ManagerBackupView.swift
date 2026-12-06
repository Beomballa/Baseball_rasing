import SwiftUI
import UniformTypeIdentifiers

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
    let baseURL: URL
    var backupWrite: ManagerBackupStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupPointerWrite: ManagerBackupStore.Write = { try $0.write(to: $1, options: .atomic) }
    var backupImportData: (() throws -> Data)?
    var backupExport: ((Data) throws -> Void)?
    let onRestored: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var current: ManagerBackupSummary?
    @State private var undo: ManagerBackupSummary?
    @State private var candidate: ManagerBackupCandidate?
    @State private var document: ManagerBackupDocument?
    @State private var importing = false
    @State private var exporting = false
    @State private var confirming = false
    @State private var working: String?
    @State private var failure: String?
    @State private var message: String?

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
                        if let current { summary(current, title: "현재 감독 저장", prefix: "managerBackupCurrent") }
                        if let candidate { preview(candidate) }
                        else { actions }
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
        .fileExporter(isPresented: $exporting, document: document, contentTypes: [.json],
                      defaultFilename: "BM-manager-backup.json", onCompletion: { exported($0) },
                      onCancellation: { message = "내보내기를 취소했습니다. 감독 저장은 그대로입니다." })
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .data], allowsMultipleSelection: false,
                      onCompletion: { imported($0) },
                      onCancellation: { message = "파일 선택을 취소했습니다. 감독 저장은 그대로입니다." })
        .managementAlert(candidate?.isUndo == true ? "복원 전 저장으로 되돌릴까요?" : "감독 저장 전체를 복원할까요?",
                         isPresented: $confirming, kind: .confirmation, identifier: "managerBackupConfirmation") {
            Button(candidate?.isUndo == true ? "되돌리기 확정" : "전체 복원 확정", action: commit)
                .disabled(working != nil)
                .accessibilityIdentifier(candidate?.isUndo == true ? "managerBackupConfirmUndo" : "managerBackupConfirmRestore")
            Button("취소", role: .cancel) { }
                .accessibilityIdentifier("managerBackupCancelConfirmation")
        } message: {
            Text("현재 \(current.map { String($0.profileCount) } ?? "미확인")명 → \(candidate.map { String($0.summary.profileCount) } ?? "0")명\n선수 저장은 바뀌지 않습니다. 현재 감독 저장 사본을 남기고 확인한 전체 저장으로 전환합니다.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("감독 저장·백업").managementFont(.screenTitle).foregroundStyle(EntryPalette.gold)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerBackupHeading")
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

    private func preview(_ candidate: ManagerBackupCandidate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(candidate.isUndo ? "되돌릴 저장 확인" : "가져온 백업 확인").managementFont(.sectionTitle).foregroundStyle(EntryPalette.gold)
                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("managerBackupPreview")
                .accessibilityValue(qaValue(candidateValues(candidate)))
            Text("현재 \(current.map { String($0.profileCount) } ?? "미확인")명 → 복원 \(candidate.summary.profileCount)명")
                .managementFont(.body).accessibilityIdentifier("managerBackupComparison")
            Text("확정하면 아래 감독 전체가 활성 저장이 됩니다. 현재 명단에 없는 감독을 더하거나 병합하지 않습니다.")
                .managementFont(.helper).fixedSize(horizontal: false, vertical: true)
            summary(candidate.summary, title: "확인한 감독", prefix: "managerBackupPreview")
            Button(candidate.isUndo ? "이 저장으로 되돌리기" : "이 백업 전체로 복원") { confirming = true }
                .buttonStyle(ManagementButtonStyle()).disabled(!idle)
                .accessibilityIdentifier(candidate.isUndo ? "managerBackupReviewUndo" : "managerBackupReviewRestore")
            Button("검증 취소", action: cancelPreview)
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                .accessibilityIdentifier("managerBackupCancelPreview")
            Button("현재 저장 다시 확인", action: reload)
                .buttonStyle(ManagementButtonStyle(variant: .secondary)).disabled(!idle)
                .accessibilityIdentifier("managerBackupReload")
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(EntryPalette.panel)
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
                Text(career.activeMatchFixtureID == nil ? "진행 중 경기 없음" : "진행 중 경기 있음").managementFont(.body)
                Text("완료 기록 \(career.completedMatchCount)경기").managementFont(.body)
            }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(Rectangle().strokeBorder(EntryPalette.border, lineWidth: 1))
            .accessibilityElement(children: .combine).accessibilityIdentifier(prefix + "Career-" + career.id.uuidString)
            .accessibilityValue(qaValue(careerValues(career)))
    }

    private func reload() {
        guard idle else { return }
        failure = nil; message = nil; current = nil; undo = nil
        do { current = try service.currentSummary() }
        catch { failure = "현재 감독 저장 조회 실패\n" + friendlyError(error) }
        do { undo = try service.undoSummary() }
        catch { failure = "복원 전 저장 조회 실패\n" + friendlyError(error) }
    }

    private func exportBackup() {
        guard idle, candidate == nil else { return }
        working = "감독 백업 만드는 중"; failure = nil; message = nil; document = nil
        Task { @MainActor in
            await Task.yield()
            defer { working = nil }
            do {
                let data = try service.exportData()
                if let backupExport, qaHooksAllowed { try backupExport(data); message = "감독 백업을 내보냈습니다. 현재 저장은 그대로입니다." }
                else { document = ManagerBackupDocument(data: data); exporting = true }
            } catch { failure = "감독 백업 내보내기 실패\n" + friendlyError(error) }
        }
    }

    private func chooseImport() {
        guard idle, candidate == nil else { return }
        failure = nil; message = nil
        if let backupImportData, qaHooksAllowed { prepareImport { try backupImportData() } }
        else { importing = true }
    }

    private func imported(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            guard urls.count == 1, let url = urls.first else { throw CocoaError(.fileReadUnknown) }
            prepareImport {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                   bytes > ManagerBackupStore.maximumArchiveBytes { throw ManagerBackupError.invalidArchive }
                return try Data(contentsOf: url, options: .mappedIfSafe)
            }
        } catch {
            if isCancelled(error) { message = "파일 선택을 취소했습니다. 감독 저장은 그대로입니다." }
            else { failure = "감독 백업 파일 읽기 실패\n" + friendlyError(error) }
        }
    }

    private func prepareImport(_ data: @escaping () throws -> Data) {
        guard working == nil, candidate == nil else { return }
        working = "감독 백업 검증 중"; failure = nil; message = nil
        Task { @MainActor in
            await Task.yield()
            defer { working = nil }
            do { candidate = try service.prepareImport(data()) }
            catch { failure = "감독 백업 검증 실패\n" + friendlyError(error) }
        }
    }

    private func prepareUndo() {
        guard idle, candidate == nil else { return }
        working = "복원 전 저장 검증 중"; failure = nil; message = nil
        Task { @MainActor in
            await Task.yield()
            defer { working = nil }
            do { candidate = try service.prepareUndo() }
            catch { failure = "복원 전 저장 검증 실패\n" + friendlyError(error) }
        }
    }

    private func commit() {
        guard working == nil, let candidate else { return }
        working = candidate.isUndo ? "복원 전 저장으로 전환 중" : "검증한 감독 저장으로 전환 중"
        failure = nil; message = nil
        Task { @MainActor in
            await Task.yield()
            defer { working = nil }
            do {
                _ = try service.commit(candidate)
                self.candidate = nil
                onRestored(); dismiss()
            } catch {
                failure = (candidate.isUndo ? "복원 전 저장으로 되돌리기 실패\n" : "감독 전체 복원 실패\n") + friendlyError(error)
            }
        }
    }

    private func cancelPreview() {
        guard idle, let candidate else { return }
        do { try service.discard(candidate); self.candidate = nil; failure = nil; message = "검증을 취소했습니다. 현재 감독 저장은 그대로입니다." }
        catch { failure = "검증 자료 정리 실패\n" + friendlyError(error) }
    }

    private func close() {
        guard idle else { return }
        if candidate != nil { cancelPreview() }
        if candidate == nil { dismiss() }
    }

    private func exported(_ result: Result<URL, Error>) {
        switch result {
        case .success: message = "감독 백업을 내보냈습니다. 현재 저장은 그대로입니다."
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
    private func qaValue(_ value: String) -> String { qaHooksAllowed ? value : "" }
    private func candidateValues(_ candidate: ManagerBackupCandidate) -> String {
        var values: [String: String] = [:]
        values["operationID"] = candidate.operationID.uuidString
        values["digest"] = candidate.archiveDigest
        values["currentFingerprint"] = candidate.currentFingerprint
        values["undo"] = String(candidate.isUndo)
        values["count"] = String(candidate.summary.profileCount)
        return json(values)
    }
    private func careerValues(_ career: ManagerBackupCareerSummary) -> String {
        var values: [String: String] = [:]
        values["id"] = career.id.uuidString
        values["teamID"] = career.teamID
        values["name"] = career.name
        values["gameDate"] = career.gameDate
        values["activeFixtureID"] = career.activeMatchFixtureID?.uuidString ?? ""
        values["completed"] = String(career.completedMatchCount)
        values["revision"] = career.worldRevision.map(String.init) ?? ""
        return json(values)
    }
    private func json(_ values: [String: String]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }
}
