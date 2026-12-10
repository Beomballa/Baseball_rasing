import Foundation
import CryptoKit

enum ManagerBackupConnectionState: String, Equatable { case unconnected, initializing, connected, legacyWorld }

struct ManagerBackupActiveMatchSummary: Equatable {
    let half: Int
    let awayScore: Int
    let homeScore: Int
}

struct ManagerBackupCareerSummary: Equatable {
    let id: UUID
    let name: String
    let teamID: String
    let gameDate: String
    let connectionState: ManagerBackupConnectionState
    let activeMatchFixtureID: UUID?
    let activeMatchSummary: ManagerBackupActiveMatchSummary?
    let completedMatchCount: Int
    let worldRevision: Int?
}

struct ManagerBackupSummary: Equatable {
    let careers: [ManagerBackupCareerSummary]
    let canUndo: Bool
    let activeProfileURL: URL
    var profileCount: Int { careers.count }
}

struct ManagerBackupCandidate {
    let operationID: UUID
    let summary: ManagerBackupSummary
    let currentFingerprint: String
    let archiveDigest: String
    let isUndo: Bool
    fileprivate let base: URL
    fileprivate let archive: ManagerBackupArchive
    fileprivate let archiveData: Data
    fileprivate let source: ManagerBackupRawWorkspace
    fileprivate let sourceWasValid: Bool
}

enum ManagerRecoverySourceKind: String, Equatable { case generation, preserved, legacy, interruptedRecovery }
struct ManagerRecoverySource: Equatable {
    let id: String
    let kind: ManagerRecoverySourceKind
    let label: String
    let summary: ManagerBackupSummary
    let fingerprint: String
}
struct ManagerRecoveryInventory: Equatable {
    let reason: String
    let blocked: Bool
    let sources: [ManagerRecoverySource]
}
struct ManagerRecoveryCandidate {
    let operationID: UUID
    let summary: ManagerBackupSummary
    let currentFingerprint: String
    let archiveDigest: String
    let sourceID: String
    fileprivate let journal: ManagerRecoveryJournal
}

enum ManagerBackupError: LocalizedError {
    case invalidArchive, invalidWorkspace, staleCandidate, noCareers, noUndo, staleWorkspace, operationFailed
    var errorDescription: String? {
        switch self {
        case .invalidArchive: "감독 백업의 형식이나 자료를 확인할 수 없습니다. 현재 저장은 변경하지 않았습니다."
        case .invalidWorkspace: "현재 감독 저장의 경로나 자료를 확인할 수 없습니다. 원본을 보존했습니다."
        case .staleCandidate: "미리보기 이후 감독 저장이나 복원 대상이 변경됐습니다. 검증을 취소한 뒤 다시 가져오거나 되돌릴 저장을 확인해 주세요."
        case .noCareers: "내보낼 감독이 없습니다. 감독을 생성한 뒤 백업해 주세요."
        case .noUndo: "유효한 복원 전 저장 사본이 없습니다. 보존된 원문은 삭제하지 않았습니다."
        case .staleWorkspace: "활성 감독 저장이 변경됐습니다. 감독 목록을 다시 열어 주세요."
        case .operationFailed: "감독 저장 작업을 완료했는지 확인할 수 없습니다. 원본과 준비 자료를 보존했습니다. 다시 확인해 주세요."
        }
    }
}

fileprivate struct ManagerBackupBlob: Codable, Equatable {
    let data: Data
    let sha256: String
}
fileprivate struct ManagerBackupEntry: Codable, Equatable {
    let id: UUID
    let world: ManagerBackupBlob?
    let connection: ManagerBackupBlob?
}
fileprivate struct ManagerBackupArchive: Codable, Equatable {
    let version: Int
    let profiles: ManagerBackupBlob
    let entries: [ManagerBackupEntry]
    let digest: String
}
fileprivate struct ManagerBackupRawFile: Codable, Equatable {
    let id: UUID
    let blob: ManagerBackupBlob
}
fileprivate struct ManagerBackupRawWorkspace: Codable, Equatable {
    let profiles: ManagerBackupBlob?
    let worlds: [ManagerBackupRawFile]
    let connections: [ManagerBackupRawFile]
    let pointer: ManagerBackupBlob?
    let seal: ManagerBackupBlob?
    let activeProfilePath: String
}
fileprivate struct ManagerRecoveryCatalogFile: Codable, Equatable {
    let path: String
    let size: Int
    let sha256: String
}
fileprivate struct ManagerRecoveryCatalog: Codable, Equatable {
    let directories: [String]
    let files: [ManagerRecoveryCatalogFile]
}
fileprivate struct ManagerRecoveryJournal: Codable, Equatable {
    let version: Int
    let operationID: UUID
    let basePath: String
    let sourceID: String
    let sourceFingerprint: String
    let archiveData: Data
    let archiveDigest: String
    let catalog: ManagerRecoveryCatalog
    let catalogFingerprint: String
    let originalPointer: ManagerBackupBlob?
    let originalSeal: ManagerBackupBlob?
}

/// Manager JSON files only. Every path is derived from a trusted base and typed UUIDs.
@MainActor final class ManagerBackupStore {
    typealias Write = (Data, URL) throws -> Void
    static let maximumArchiveBytes = 128 * 1_024 * 1_024
    static let maximumItemBytes = 64 * 1_024 * 1_024
    private static let maximumRawBytes = 96 * 1_024 * 1_024
    private static let generationSuffix = ".manager-generations-v1"
    private let base: URL
    private let write: Write
    private let pointerWrite: Write

    private struct Content: Codable { let version: Int; let profiles: ManagerBackupBlob; let entries: [ManagerBackupEntry] }
    private struct Pointer: Codable, Equatable {
        let version: Int
        let generationID: UUID
        let operationID: UUID
        let archiveDigest: String
        let sourceFingerprint: String
        let previousBackupID: UUID
        let previousWasValid: Bool
    }
    private struct Intent: Codable, Equatable {
        let version: Int
        let operationID: UUID
        let archiveDigest: String
        let sourceFingerprint: String
    }
    private struct Seal: Codable {
        enum Phase: String, Codable { case prepared, activated }
        let version: Int
        let operationID: UUID
        let sourceFingerprint: String
        let phase: Phase
    }
    private struct Preserved: Codable {
        let version: Int
        let operationID: UUID
        let fingerprint: String
        let raw: ManagerBackupRawWorkspace
        let wasValid: Bool
    }
    private struct Connection: Codable {
        enum Phase: String, Codable { case initializing, connected }
        let version: Int
        let managerID: UUID
        let worldID: UUID
        let seed: UInt64
        let phase: Phase
    }

    init(profileURL: URL, write: @escaping Write = { try $0.write(to: $1, options: .atomic) },
         pointerWrite: @escaping Write = { try $0.write(to: $1, options: .atomic) }) {
        base = Self.normalized(profileURL)
        self.write = write; self.pointerWrite = pointerWrite
    }

    static func activeProfileURL(for baseURL: URL) throws -> URL {
        try selectedProfileURL(for: baseURL, requireProfile: true)
    }

    private static func selectedProfileURL(for baseURL: URL, requireProfile: Bool) throws -> URL {
        do {
            let base = try checkedBase(baseURL)
            guard let pointer = try pointer(for: base) else {
                guard try seal(for: base) == nil else { throw ManagerBackupError.invalidWorkspace }
                return base
            }
            guard let seal = try seal(for: base), seal.phase == .activated
                || (seal.operationID == pointer.operationID && seal.sourceFingerprint == pointer.sourceFingerprint) else {
                throw ManagerBackupError.invalidWorkspace
            }
            let selected = generationProfile(base: base, id: pointer.generationID)
            try rejectSymlinks(selected)
            if requireProfile {
                let attributes = try FileManager.default.attributesOfItem(atPath: selected.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { throw ManagerBackupError.invalidWorkspace }
            }
            return selected
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.invalidWorkspace }
    }

    static func assertActiveProfile(_ profileURL: URL) throws {
        do {
            let profile = normalized(profileURL)
            try rejectSymlinks(profile)
            let base = try baseURL(for: profile)
            guard try activeProfileURL(for: base) == profile else { throw ManagerBackupError.staleWorkspace }
            if profile != base {
                let attributes = try FileManager.default.attributesOfItem(atPath: profile.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { throw ManagerBackupError.invalidWorkspace }
            }
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.invalidWorkspace }
    }

    func currentSummary() throws -> ManagerBackupSummary {
        do {
            let raw = try capture(), archive = try archive(from: raw)
            let rows = try validate(archive)
            return ManagerBackupSummary(careers: rows, canUndo: (try? undoSummary()) != nil,
                                        activeProfileURL: URL(fileURLWithPath: raw.activeProfilePath))
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.invalidWorkspace }
    }

    func exportData() throws -> Data {
        do {
            let archive = try archive(from: capture())
            guard !(try validate(archive)).isEmpty else { throw ManagerBackupError.noCareers }
            let data = try Self.encode(archive)
            guard data.count <= Self.maximumArchiveBytes else { throw ManagerBackupError.invalidArchive }
            return data
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.operationFailed }
    }

    func prepareImport(_ data: Data) throws -> ManagerBackupCandidate {
        do {
            guard data.count <= Self.maximumArchiveBytes else { throw ManagerBackupError.invalidArchive }
            try strictArchiveShape(data)
            let archive = try JSONDecoder().decode(ManagerBackupArchive.self, from: data)
            return try prepare(archive, data: data, isUndo: false)
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.invalidArchive }
    }

    func undoSummary() throws -> ManagerBackupSummary? {
        do {
            _ = try Self.selectedProfileURL(for: base, requireProfile: false)
            guard let pointer = try Self.pointer(for: base), pointer.previousWasValid else { return nil }
            let preserved = try readPreserved(pointer.previousBackupID)
            guard preserved.wasValid else { return nil }
            let rows = try validate(archive(from: preserved.raw))
            return ManagerBackupSummary(careers: rows, canUndo: false, activeProfileURL: URL(fileURLWithPath: preserved.raw.activeProfilePath))
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.invalidWorkspace }
    }

    func prepareUndo() throws -> ManagerBackupCandidate {
        do {
            _ = try Self.selectedProfileURL(for: base, requireProfile: false)
            guard let pointer = try Self.pointer(for: base), pointer.previousWasValid else { throw ManagerBackupError.noUndo }
            let preserved = try readPreserved(pointer.previousBackupID)
            guard preserved.wasValid else { throw ManagerBackupError.noUndo }
            let archive = try archive(from: preserved.raw)
            return try prepare(archive, data: Self.encode(archive), isUndo: true)
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.operationFailed }
    }

    func commit(_ candidate: ManagerBackupCandidate) throws -> ManagerBackupSummary {
        do {
            try check(candidate)
            if let pointer = try Self.pointer(for: base), pointer.operationID == candidate.operationID {
                guard matches(pointer, candidate) else { throw ManagerBackupError.staleCandidate }
                try acknowledgeActivation(candidate)
                return try currentSummary()
            }
            try resumeOwnUncommittedSeal(candidate)
            guard try fingerprint(capture()) == candidate.currentFingerprint else { throw ManagerBackupError.staleCandidate }
            _ = try validate(candidate.archive)
            try recoverPreviousActivationIfNeeded(for: candidate)
            let intent = intent(for: candidate), folder = generationFolder(candidate.operationID)
            try createOwnedDirectory(folder)
            try writeOnce(try Self.encode(intent), to: folder.appendingPathComponent("intent.json"))
            try stage(candidate.archive, at: Self.generationProfile(base: base, id: candidate.operationID), injected: true)
            let staged = try capture(profile: Self.generationProfile(base: base, id: candidate.operationID), pointer: nil)
            let stagedArchive = try archive(from: staged)
            guard stagedArchive.profiles == candidate.archive.profiles,
                  stagedArchive.entries == candidate.archive.entries.sorted(by: { $0.id.uuidString < $1.id.uuidString }) else {
                throw ManagerBackupError.invalidWorkspace
            }
            let preservation = Preserved(version: 1, operationID: candidate.operationID, fingerprint: candidate.currentFingerprint,
                raw: candidate.source, wasValid: candidate.sourceWasValid)
            try createOwnedDirectory(preservedRoot)
            try writeOnce(try Self.encode(preservation), to: preservedURL(candidate.operationID))
            guard try fingerprint(capture()) == candidate.currentFingerprint else { throw ManagerBackupError.staleCandidate }
            let next = Pointer(version: 1, generationID: candidate.operationID, operationID: candidate.operationID,
                archiveDigest: candidate.archiveDigest, sourceFingerprint: candidate.currentFingerprint,
                previousBackupID: candidate.operationID, previousWasValid: candidate.sourceWasValid)
            let previousPointer = try Self.pointer(for: base)
            let existingSeal = try Self.seal(for: base)
            if previousPointer != nil {
                guard existingSeal?.phase == .activated else { throw ManagerBackupError.operationFailed }
            }
            let createdSeal = existingSeal == nil
            if createdSeal {
                guard previousPointer == nil else { throw ManagerBackupError.invalidWorkspace }
                let bytes = try Self.encode(Seal(version: 1, operationID: candidate.operationID,
                    sourceFingerprint: candidate.currentFingerprint, phase: .prepared))
                do { try writeOnce(bytes, to: Self.sealURL(base)) }
                catch {
                    guard let observed = try? Self.readBlob(Self.sealURL(base), limit: 4_096), observed.data == bytes else {
                        throw ManagerBackupError.operationFailed
                    }
                }
            }
            do { try pointerWrite(Self.encode(next), Self.pointerURL(base)) }
            catch {
                do {
                    let observed = try Self.pointer(for: base)
                    if let observed, matches(observed, candidate) { /* Committed despite the writer's response. */ }
                    else {
                        if observed == nil && previousPointer == nil && createdSeal {
                            try removeUncommittedSeal(candidate)
                        }
                        throw ManagerBackupError.operationFailed
                    }
                } catch { throw ManagerBackupError.operationFailed }
            }
            guard let observed = try Self.pointer(for: base), matches(observed, candidate) else { throw ManagerBackupError.operationFailed }
            try acknowledgeActivation(candidate)
            return try currentSummary()
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.operationFailed }
    }

    func discard(_ candidate: ManagerBackupCandidate) throws {
        do {
            try check(candidate)
            guard try Self.pointer(for: base)?.operationID != candidate.operationID else { throw ManagerBackupError.staleCandidate }
            let folder = previewFolder(candidate.operationID)
            try Self.rejectSymlinks(folder)
            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.operationFailed }
    }

    func recoveryInventory() throws -> ManagerRecoveryInventory {
        do {
            let catalog = try recoveryCatalog(), sources = try recoveryChoices(catalog: catalog).map(\.source)
            guard try recoveryFingerprint(recoveryCatalog()) == recoveryFingerprint(catalog) else { throw ManagerBackupError.staleCandidate }
            let blocked = (try? capture()) == nil
            return ManagerRecoveryInventory(reason: blocked
                ? "활성 저장 위치를 확인할 수 없습니다. 검증된 사본을 직접 선택해 새 저장으로 복구할 수 있습니다."
                : "현재 저장 경로를 확인했습니다. 사본은 활성 여부를 추정하지 않고 직접 선택할 수 있습니다.",
                blocked: blocked, sources: sources.sorted { $0.id < $1.id })
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.invalidWorkspace }
    }

    func prepareRecovery(sourceID: String) throws -> ManagerRecoveryCandidate {
        do {
            let catalog = try recoveryCatalog()
            guard let choice = try recoveryChoices(catalog: catalog).first(where: { $0.source.id == sourceID }) else {
                throw ManagerBackupError.invalidArchive
            }
            if let journal = choice.journal {
                _ = try checkRecoveryCatalog(journal)
                return try recoveryCandidate(journal, presentedSourceID: sourceID)
            }
            return try prepareRecovery(data: choice.data, sourceID: sourceID, sourceFingerprint: choice.source.fingerprint, catalog: catalog)
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.operationFailed }
    }

    func prepareRecoveryImport(_ data: Data) throws -> ManagerRecoveryCandidate {
        do {
            guard data.count <= Self.maximumArchiveBytes else { throw ManagerBackupError.invalidArchive }
            try strictArchiveShape(data)
            _ = try validate(JSONDecoder().decode(ManagerBackupArchive.self, from: data))
            return try prepareRecovery(data: data, sourceID: "external:" + Self.hash(data),
                sourceFingerprint: Self.hash(data), catalog: recoveryCatalog())
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.invalidArchive }
    }

    func commitRecovery(_ candidate: ManagerRecoveryCandidate) throws -> ManagerBackupSummary {
        do {
            let journal = try checkRecoveryCandidate(candidate)
            var phase = try checkRecoveryCatalog(journal)
            if phase == 3 { return try currentSummary() }
            let archive = try JSONDecoder().decode(ManagerBackupArchive.self, from: journal.archiveData)
            _ = try validate(archive)
            if phase < 2 {
                let folder = generationFolder(journal.operationID)
                try createOwnedDirectory(folder)
                try writeOnce(Self.encode(Intent(version: 1, operationID: journal.operationID,
                    archiveDigest: journal.archiveDigest, sourceFingerprint: journal.catalogFingerprint)), to: folder.appendingPathComponent("intent.json"))
                try stage(archive, at: Self.generationProfile(base: base, id: journal.operationID), injected: true)
                let staged = try self.archive(from: capture(profile: Self.generationProfile(base: base, id: journal.operationID), pointer: nil))
                guard staged.profiles == archive.profiles,
                      staged.entries == archive.entries.sorted(by: { $0.id.uuidString < $1.id.uuidString }) else { throw ManagerBackupError.invalidWorkspace }
            }
            phase = try checkRecoveryCatalog(journal)
            if phase == 0 {
                let bytes = try Self.encode(Seal(version: 1, operationID: journal.operationID,
                    sourceFingerprint: journal.catalogFingerprint, phase: .prepared))
                try writeRecoveryMarker(bytes, to: Self.sealURL(base), pointer: false)
            }
            phase = try checkRecoveryCatalog(journal)
            if phase == 1 { try writeRecoveryMarker(Self.encode(recoveryPointer(journal)), to: Self.pointerURL(base), pointer: true) }
            phase = try checkRecoveryCatalog(journal)
            if phase == 2 { try finishActivation(operationID: journal.operationID, sourceFingerprint: journal.catalogFingerprint) }
            guard try checkRecoveryCatalog(journal) == 3 else { throw ManagerBackupError.operationFailed }
            return try currentSummary()
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.operationFailed }
    }

    func discardRecovery(_ candidate: ManagerRecoveryCandidate) throws {
        do {
            let journal = try checkRecoveryCandidate(candidate), phase = try checkRecoveryCatalog(journal)
            guard phase == 0, !FileManager.default.fileExists(atPath: generationFolder(journal.operationID).path) else {
                throw ManagerBackupError.staleCandidate
            }
            try Self.rejectSymlinks(recoveryFolder(journal.operationID))
            try FileManager.default.removeItem(at: recoveryFolder(journal.operationID))
        } catch let error as ManagerBackupError { throw error }
        catch { throw ManagerBackupError.operationFailed }
    }

    private struct RecoveryChoice {
        let source: ManagerRecoverySource
        let data: Data
        var journal: ManagerRecoveryJournal? = nil
    }

    private func recoveryChoices(catalog: ManagerRecoveryCatalog) throws -> [RecoveryChoice] {
        let parent = base.deletingLastPathComponent().path + "/"
        func relative(_ url: URL) -> String { String(url.path.dropFirst(parent.count)) }
        func ids(in root: URL, directories: Bool) -> [UUID] {
            let prefix = relative(root) + "/"
            let paths = directories ? catalog.directories : catalog.files.map(\.path)
            return paths.compactMap { path in
                guard path.hasPrefix(prefix) else { return nil }
                let name = String(path.dropFirst(prefix.count))
                guard !name.contains("/") else { return nil }
                return UUID(uuidString: directories ? name : String(name.dropLast(5)))
            }.sorted { $0.uuidString < $1.uuidString }
        }
        func choice(id: String, kind: ManagerRecoverySourceKind, label: String, archive: ManagerBackupArchive,
                    location: URL, proof: [String]) throws -> RecoveryChoice {
            let rows = try validate(archive), data = try Self.encode(archive)
            let fingerprint = Self.hash(Data(([Self.hash(data)] + proof).joined(separator: "/").utf8))
            return RecoveryChoice(source: ManagerRecoverySource(id: id, kind: kind, label: label,
                summary: ManagerBackupSummary(careers: rows, canUndo: false, activeProfileURL: location), fingerprint: fingerprint), data: data)
        }
        var result: [RecoveryChoice] = []
        if let legacy = try? archive(from: capture(profile: base, pointer: nil)),
           let value = try? choice(id: "legacy", kind: .legacy, label: "이전 저장 위치 · 활성 여부를 뜻하지 않음",
                archive: legacy, location: base, proof: []) { result.append(value) }
        let genRoot = URL(fileURLWithPath: base.path + Self.generationSuffix, isDirectory: true)
        for id in ids(in: genRoot, directories: true) {
            do {
                let manifest = generationFolder(id).appendingPathComponent("intent.json")
                guard let blob = try Self.readBlob(manifest, limit: 4_096) else { continue }
                let intent = try JSONDecoder().decode(Intent.self, from: blob.data)
                guard intent.version == 1, intent.operationID == id, Self.validHash(intent.archiveDigest), Self.validHash(intent.sourceFingerprint) else { continue }
                let profile = Self.generationProfile(base: base, id: id), archive = try self.archive(from: capture(profile: profile, pointer: nil))
                var proof = [blob.sha256]
                if let preserved = try? readPreserved(id), preserved.fingerprint == intent.sourceFingerprint,
                   let raw = try Self.readBlob(preservedURL(id), limit: Self.maximumArchiveBytes * 2) {
                    // Legacy intents did not record required target files. An unconnected row here
                    // could also be a connected profile whose two link files were lost.
                    guard archive.entries.allSatisfy({ $0.world != nil || $0.connection != nil }) else { continue }
                    proof.append(raw.sha256)
                } else {
                    let journal = try readRecoveryJournal(id)
                    guard intent == Intent(version: 1, operationID: id, archiveDigest: journal.archiveDigest, sourceFingerprint: journal.catalogFingerprint) else { continue }
                    try validateRecoveryGeneration(archive, against: journal)
                    guard let raw = try Self.readBlob(recoveryURL(id), limit: Self.maximumArchiveBytes * 2) else { continue }
                    proof.append(raw.sha256)
                }
                result.append(try choice(id: "generation:" + id.uuidString, kind: .generation,
                    label: "검증된 저장 세대 · 전환 전 준비 자료일 수 있음", archive: archive, location: profile, proof: proof))
            } catch { continue }
        }
        for id in ids(in: preservedRoot, directories: false) {
            do {
                let preserved = try readPreserved(id)
                guard preserved.wasValid, ownsRecoveryProfilePath(preserved.raw.activeProfilePath),
                      let blob = try Self.readBlob(preservedURL(id), limit: Self.maximumArchiveBytes * 2) else { continue }
                result.append(try choice(id: "preserved:" + id.uuidString, kind: .preserved, label: "검증된 복원 전 보존 사본",
                    archive: archive(from: preserved.raw), location: URL(fileURLWithPath: preserved.raw.activeProfilePath), proof: [blob.sha256]))
            } catch { continue }
        }
        for id in ids(in: recoveryRoot, directories: true) {
            do {
                let journal = try readRecoveryJournal(id), phase = try checkRecoveryCatalog(journal)
                guard phase < 3, let blob = try Self.readBlob(recoveryURL(id), limit: Self.maximumArchiveBytes * 2) else { continue }
                let archive = try JSONDecoder().decode(ManagerBackupArchive.self, from: journal.archiveData)
                var value = try choice(id: "recovery:" + id.uuidString, kind: .interruptedRecovery,
                    label: "이전에 준비한 복구 · 같은 작업 이어서 확인", archive: archive,
                    location: Self.generationProfile(base: base, id: id), proof: [blob.sha256])
                value.journal = journal; result.append(value)
            } catch { continue }
        }
        return result
    }

    private func prepareRecovery(data: Data, sourceID: String, sourceFingerprint: String,
                                 catalog: ManagerRecoveryCatalog) throws -> ManagerRecoveryCandidate {
        let archive = try JSONDecoder().decode(ManagerBackupArchive.self, from: data)
        _ = try validate(archive)
        let id = UUID(), fingerprint = try recoveryFingerprint(catalog)
        guard !FileManager.default.fileExists(atPath: generationFolder(id).path), !FileManager.default.fileExists(atPath: recoveryFolder(id).path),
              try recoveryFingerprint(recoveryCatalog()) == fingerprint else { throw ManagerBackupError.staleCandidate }
        let journal = ManagerRecoveryJournal(version: 1, operationID: id, basePath: base.path, sourceID: sourceID,
            sourceFingerprint: sourceFingerprint, archiveData: data, archiveDigest: Self.hash(data), catalog: catalog,
            catalogFingerprint: fingerprint, originalPointer: try Self.readBlob(Self.pointerURL(base), limit: 1_024 * 1_024),
            originalSeal: try Self.readBlob(Self.sealURL(base), limit: 1_024 * 1_024))
        let bytes = try Self.encode(journal)
        guard bytes.count <= Self.maximumArchiveBytes * 2 else { throw ManagerBackupError.invalidArchive }
        try createOwnedDirectory(recoveryFolder(id))
        do { try writeOnce(bytes, to: recoveryURL(id)) }
        catch {
            guard let observed = try? Self.readBlob(recoveryURL(id), limit: Self.maximumArchiveBytes * 2), observed.data == bytes else {
                throw ManagerBackupError.operationFailed
            }
        }
        _ = try checkRecoveryCatalog(journal)
        return try recoveryCandidate(journal, presentedSourceID: sourceID)
    }

    private func recoveryCandidate(_ journal: ManagerRecoveryJournal, presentedSourceID: String) throws -> ManagerRecoveryCandidate {
        let archive = try JSONDecoder().decode(ManagerBackupArchive.self, from: journal.archiveData), rows = try validate(archive)
        return ManagerRecoveryCandidate(operationID: journal.operationID,
            summary: ManagerBackupSummary(careers: rows, canUndo: false, activeProfileURL: Self.generationProfile(base: base, id: journal.operationID)),
            currentFingerprint: journal.catalogFingerprint, archiveDigest: journal.archiveDigest,
            sourceID: presentedSourceID, journal: journal)
    }

    private func checkRecoveryCandidate(_ candidate: ManagerRecoveryCandidate) throws -> ManagerRecoveryJournal {
        let journal = try readRecoveryJournal(candidate.operationID)
        guard journal == candidate.journal, candidate.currentFingerprint == journal.catalogFingerprint,
              candidate.archiveDigest == journal.archiveDigest,
              candidate.sourceID == journal.sourceID || candidate.sourceID == "recovery:" + journal.operationID.uuidString else {
            throw ManagerBackupError.staleCandidate
        }
        return journal
    }

    private func writeRecoveryMarker(_ bytes: Data, to url: URL, pointer: Bool) throws {
        try Self.rejectSymlinks(url)
        do { if pointer { try pointerWrite(bytes, url) } else { try write(bytes, url) } }
        catch {
            guard let observed = try? Self.readBlob(url, limit: 1_024 * 1_024), observed.data == bytes else { throw ManagerBackupError.operationFailed }
        }
    }

    private func prepare(_ archive: ManagerBackupArchive, data: Data, isUndo: Bool) throws -> ManagerBackupCandidate {
        let rows = try validate(archive), source = try capture(), id = UUID()
        let fingerprint = try fingerprint(source)
        let valid = (try? validate(self.archive(from: source))) != nil
        let summary = ManagerBackupSummary(careers: rows, canUndo: valid,
            activeProfileURL: Self.generationProfile(base: base, id: id))
        let candidate = ManagerBackupCandidate(operationID: id, summary: summary, currentFingerprint: fingerprint,
            archiveDigest: Self.hash(data), isUndo: isUndo, base: base, archive: archive, archiveData: data,
            source: source, sourceWasValid: valid)
        let folder = previewFolder(id)
        try createOwnedDirectory(folder)
        try write(try Self.encode(intent(for: candidate)), folder.appendingPathComponent("intent.json"))
        return candidate
    }

    private func check(_ candidate: ManagerBackupCandidate) throws {
        guard candidate.base == base, try Self.checkedBase(base) == base,
              Self.hash(candidate.archiveData) == candidate.archiveDigest,
              try JSONDecoder().decode(ManagerBackupArchive.self, from: candidate.archiveData) == candidate.archive else {
            throw ManagerBackupError.staleCandidate
        }
        let manifest = previewFolder(candidate.operationID).appendingPathComponent("intent.json")
        guard let blob = try Self.readBlob(manifest, limit: 4_096),
              try JSONDecoder().decode(Intent.self, from: blob.data) == intent(for: candidate) else { throw ManagerBackupError.staleCandidate }
    }
    private func intent(for candidate: ManagerBackupCandidate) -> Intent {
        Intent(version: 1, operationID: candidate.operationID, archiveDigest: candidate.archiveDigest, sourceFingerprint: candidate.currentFingerprint)
    }
    private func matches(_ pointer: Pointer, _ candidate: ManagerBackupCandidate) -> Bool {
        pointer.generationID == candidate.operationID && pointer.operationID == candidate.operationID
            && pointer.archiveDigest == candidate.archiveDigest && pointer.sourceFingerprint == candidate.currentFingerprint
            && pointer.previousBackupID == candidate.operationID && pointer.previousWasValid == candidate.sourceWasValid
    }

    private var previewRoot: URL { base.appendingPathExtension("manager-previews-v1") }
    private var preservedRoot: URL { base.appendingPathExtension("manager-preserved-v1") }
    private var recoveryRoot: URL { base.appendingPathExtension("manager-recovery-v1") }
    private func previewFolder(_ id: UUID) -> URL { previewRoot.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func generationFolder(_ id: UUID) -> URL { Self.generationProfile(base: base, id: id).deletingLastPathComponent() }
    private func preservedURL(_ id: UUID) -> URL { preservedRoot.appendingPathComponent(id.uuidString + ".json") }
    private func recoveryFolder(_ id: UUID) -> URL { recoveryRoot.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func recoveryURL(_ id: UUID) -> URL { recoveryFolder(id).appendingPathComponent("journal.json") }

    private func recoveryCatalog() throws -> ManagerRecoveryCatalog {
        _ = try Self.checkedBase(base)
        let parent = base.deletingLastPathComponent().path + "/"
        var directories: [String] = [], files: [ManagerRecoveryCatalogFile] = [], total = 0
        func relative(_ url: URL) throws -> String {
            guard url.path.hasPrefix(parent) else { throw ManagerBackupError.invalidWorkspace }
            return String(url.path.dropFirst(parent.count))
        }
        func children(_ directory: URL, record: Bool = true) throws -> [URL] {
            try Self.rejectSymlinks(directory)
            guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
            let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
            guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw ManagerBackupError.invalidWorkspace }
            if record { directories.append(try relative(directory)) }
            let list = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent != ".DS_Store" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            guard list.count <= 64, directories.count <= 512 else { throw ManagerBackupError.invalidWorkspace }
            return list
        }
        func file(_ url: URL, limit: Int = ManagerBackupStore.maximumItemBytes) throws {
            guard let blob = try Self.readBlob(url, limit: limit) else { return }
            total += blob.data.count
            guard total <= 512 * 1_024 * 1_024, files.count < 1_024 else { throw ManagerBackupError.invalidWorkspace }
            files.append(ManagerRecoveryCatalogFile(path: try relative(url), size: blob.data.count, sha256: blob.sha256))
        }
        func uuidFile(_ url: URL) throws -> UUID {
            guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                  url.lastPathComponent == id.uuidString + ".json" else { throw ManagerBackupError.invalidWorkspace }
            return id
        }
        func uuidFolder(_ url: URL) throws -> UUID {
            guard let id = UUID(uuidString: url.lastPathComponent), url.lastPathComponent == id.uuidString else {
                throw ManagerBackupError.invalidWorkspace
            }
            return id
        }
        func workspace(_ profile: URL) throws {
            try file(profile)
            for suffix in ["worlds-v1", "connections-v1"] {
                for entry in try children(profile.appendingPathExtension(suffix)) { _ = try uuidFile(entry); try file(entry) }
            }
        }
        try workspace(base)
        try file(Self.pointerURL(base), limit: 1_024 * 1_024)
        try file(Self.sealURL(base), limit: 1_024 * 1_024)
        let generations = URL(fileURLWithPath: base.path + Self.generationSuffix, isDirectory: true)
        for directory in try children(generations, record: false) {
            _ = try uuidFolder(directory)
            let list = try children(directory)
            let allowed: Set<String> = ["intent.json", "profiles-v1.json", "profiles-v1.json.worlds-v1", "profiles-v1.json.connections-v1"]
            guard list.allSatisfy({ allowed.contains($0.lastPathComponent) }) else { throw ManagerBackupError.invalidWorkspace }
            try file(directory.appendingPathComponent("intent.json"), limit: 4_096)
            try workspace(directory.appendingPathComponent("profiles-v1.json"))
        }
        for entry in try children(preservedRoot, record: false) { _ = try uuidFile(entry); try file(entry, limit: Self.maximumArchiveBytes * 2) }
        for (root, name, limit) in [(previewRoot, "intent.json", 4_096), (recoveryRoot, "journal.json", Self.maximumArchiveBytes * 2)] {
            for directory in try children(root, record: false) {
                _ = try uuidFolder(directory)
                let list = try children(directory)
                guard list.allSatisfy({ $0.lastPathComponent == name }) else { throw ManagerBackupError.invalidWorkspace }
                try file(directory.appendingPathComponent(name), limit: limit)
            }
        }
        guard Set(files.map(\.path)).count == files.count, Set(directories).count == directories.count else {
            throw ManagerBackupError.invalidWorkspace
        }
        return ManagerRecoveryCatalog(directories: directories.sorted(), files: files.sorted { $0.path < $1.path })
    }

    private func recoveryFingerprint(_ catalog: ManagerRecoveryCatalog) throws -> String { Self.hash(try Self.encode(catalog)) }

    private func readRecoveryJournal(_ id: UUID) throws -> ManagerRecoveryJournal {
        guard let blob = try Self.readBlob(recoveryURL(id), limit: Self.maximumArchiveBytes * 2) else { throw ManagerBackupError.invalidWorkspace }
        let value = try JSONDecoder().decode(ManagerRecoveryJournal.self, from: blob.data)
        guard value.version == 1, value.operationID == id, value.basePath == base.path,
              value.archiveData.count <= Self.maximumArchiveBytes, value.archiveDigest == Self.hash(value.archiveData),
              Self.validHash(value.sourceFingerprint), try recoveryFingerprint(value.catalog) == value.catalogFingerprint,
              value.catalog.files.count <= 1_024, value.catalog.directories.count <= 512,
              value.catalog.directories == value.catalog.directories.sorted(), Set(value.catalog.directories).count == value.catalog.directories.count,
              value.catalog.files.map(\.path) == value.catalog.files.map(\.path).sorted(),
              Set(value.catalog.files.map(\.path)).count == value.catalog.files.count else { throw ManagerBackupError.invalidWorkspace }
        let source = value.sourceID
        let sourceValid = source == "legacy" || ["generation:", "preserved:"].contains { prefix in
            guard source.hasPrefix(prefix), let uuid = UUID(uuidString: String(source.dropFirst(prefix.count))) else { return false }
            return source == prefix + uuid.uuidString
        } || (source.hasPrefix("external:") && String(source.dropFirst("external:".count)) == value.archiveDigest && value.sourceFingerprint == value.archiveDigest)
        func safePath(_ path: String) -> Bool {
            !path.hasPrefix("/") && !path.contains("\0") && !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." })
        }
        guard sourceValid, value.catalog.directories.allSatisfy(safePath),
              value.catalog.files.allSatisfy({ safePath($0.path) && $0.size >= 0 && $0.size <= Self.maximumArchiveBytes * 2 && Self.validHash($0.sha256) }),
              value.catalog.files.reduce(0, { $0 + $1.size }) <= 512 * 1_024 * 1_024 else { throw ManagerBackupError.invalidWorkspace }
        for marker in [value.originalPointer, value.originalSeal].compactMap({ $0 }) {
            guard marker.data.count <= 1_024 * 1_024, marker.sha256 == Self.hash(marker.data) else { throw ManagerBackupError.invalidWorkspace }
        }
        for (name, blob) in [(base.lastPathComponent + ".active-v1.json", value.originalPointer),
                             (base.lastPathComponent + ".activation-v1.json", value.originalSeal)] {
            let file = value.catalog.files.first { $0.path == name }
            guard file?.sha256 == blob?.sha256, file?.size == blob?.data.count else { throw ManagerBackupError.invalidWorkspace }
        }
        try strictArchiveShape(value.archiveData)
        _ = try validate(JSONDecoder().decode(ManagerBackupArchive.self, from: value.archiveData))
        return value
    }

    private func recoveryExpectedFiles(_ journal: ManagerRecoveryJournal, currentArchive: ManagerBackupArchive? = nil) throws -> [String: Data] {
        let parent = base.deletingLastPathComponent().path + "/"
        func path(_ url: URL) -> String { String(url.path.dropFirst(parent.count)) }
        let archive = try currentArchive ?? JSONDecoder().decode(ManagerBackupArchive.self, from: journal.archiveData)
        let profile = Self.generationProfile(base: base, id: journal.operationID)
        let intent = Intent(version: 1, operationID: journal.operationID, archiveDigest: journal.archiveDigest, sourceFingerprint: journal.catalogFingerprint)
        var result = [path(recoveryURL(journal.operationID)): try Self.encode(journal),
                      path(profile.deletingLastPathComponent().appendingPathComponent("intent.json")): try Self.encode(intent),
                      path(profile): archive.profiles.data]
        for entry in archive.entries {
            if let world = entry.world { result[path(profile.appendingPathExtension("worlds-v1").appendingPathComponent(entry.id.uuidString + ".json"))] = world.data }
            if let connection = entry.connection { result[path(profile.appendingPathExtension("connections-v1").appendingPathComponent(entry.id.uuidString + ".json"))] = connection.data }
        }
        return result
    }

    /// Only this journal's exact new artifacts and ordered marker states may differ from the preview.
    private func checkRecoveryCatalog(_ journal: ManagerRecoveryJournal) throws -> Int {
        let current = try recoveryCatalog()
        let prefix = base.deletingLastPathComponent().path + "/"
        func relative(_ url: URL) -> String { String(url.path.dropFirst(prefix.count)) }
        let gen = relative(generationFolder(journal.operationID)), ownJournal = relative(recoveryFolder(journal.operationID))
        let owned: (String) -> Bool = { $0 == gen || $0.hasPrefix(gen + "/") || $0 == ownJournal || $0.hasPrefix(ownJournal + "/") }
        guard !journal.catalog.files.contains(where: { owned($0.path) }), !journal.catalog.directories.contains(where: owned) else {
            throw ManagerBackupError.invalidWorkspace
        }
        let pointerPath = relative(Self.pointerURL(base)), sealPath = relative(Self.sealURL(base))
        func marker(_ blob: ManagerBackupBlob?, path: String) -> ManagerRecoveryCatalogFile? {
            blob.map { ManagerRecoveryCatalogFile(path: path, size: $0.data.count, sha256: $0.sha256) }
        }
        let original = [marker(journal.originalPointer, path: pointerPath), marker(journal.originalSeal, path: sealPath)].compactMap { $0 }.sorted { $0.path < $1.path }
        guard journal.catalog.files.filter({ $0.path == pointerPath || $0.path == sealPath }) == original else { throw ManagerBackupError.invalidWorkspace }
        let pointer = recoveryPointer(journal)
        let prepared = Seal(version: 1, operationID: journal.operationID, sourceFingerprint: journal.catalogFingerprint, phase: .prepared)
        let activated = Seal(version: 1, operationID: journal.operationID, sourceFingerprint: journal.catalogFingerprint, phase: .activated)
        func encoded<T: Encodable>(_ value: T, path: String) throws -> ManagerRecoveryCatalogFile {
            let bytes = try Self.encode(value); return ManagerRecoveryCatalogFile(path: path, size: bytes.count, sha256: Self.hash(bytes))
        }
        let newPointer = try encoded(pointer, path: pointerPath), newPrepared = try encoded(prepared, path: sealPath), newActivated = try encoded(activated, path: sealPath)
        let states = [original,
            [marker(journal.originalPointer, path: pointerPath), newPrepared].compactMap { $0 }.sorted { $0.path < $1.path },
            [newPointer, newPrepared].sorted { $0.path < $1.path }, [newPointer, newActivated].sorted { $0.path < $1.path }]
        let markers = current.files.filter { $0.path == pointerPath || $0.path == sealPath }
        guard let phase = states.firstIndex(of: markers) else { throw ManagerBackupError.staleCandidate }
        var expected = try recoveryExpectedFiles(journal)
        if phase >= 2 {
            let active = try archive(from: capture(profile: Self.generationProfile(base: base, id: journal.operationID), pointer: nil))
            try validateRecoveryGeneration(active, against: journal)
            expected = try recoveryExpectedFiles(journal, currentArchive: active)
        }
        let allowedDirectories: Set<String> = [gen, ownJournal, gen + "/profiles-v1.json.worlds-v1", gen + "/profiles-v1.json.connections-v1"]
        for file in current.files where owned(file.path) {
            guard let data = expected[file.path], file.size == data.count, file.sha256 == Self.hash(data) else { throw ManagerBackupError.staleCandidate }
        }
        guard current.directories.filter(owned).allSatisfy({ allowedDirectories.contains($0) }) else { throw ManagerBackupError.staleCandidate }
        let nonMarkers: (ManagerRecoveryCatalogFile) -> Bool = { !owned($0.path) && $0.path != pointerPath && $0.path != sealPath }
        guard current.files.filter(nonMarkers) == journal.catalog.files.filter(nonMarkers),
              current.directories.filter({ !owned($0) }) == journal.catalog.directories else { throw ManagerBackupError.staleCandidate }
        return phase
    }

    private func validateRecoveryGeneration(_ current: ManagerBackupArchive, against journal: ManagerRecoveryJournal) throws {
        _ = try validate(current)
        let original = try JSONDecoder().decode(ManagerBackupArchive.self, from: journal.archiveData)
        struct Profiles: Decodable { let version: Int; let careers: [ManagerCareer] }
        let before = try JSONDecoder().decode(Profiles.self, from: original.profiles.data).careers
        let after = try JSONDecoder().decode(Profiles.self, from: current.profiles.data).careers
        for profile in before {
            guard let now = after.first(where: { $0.id == profile.id }), now.name == profile.name,
                  now.teamID == profile.teamID, now.leagueID == profile.leagueID, now.startDate == profile.startDate,
                  now.gameDate >= profile.gameDate else { throw ManagerBackupError.invalidArchive }
        }
        for entry in original.entries {
            guard let now = current.entries.first(where: { $0.id == entry.id }) else { throw ManagerBackupError.invalidArchive }
            if let blob = entry.connection {
                guard let actual = now.connection else { throw ManagerBackupError.invalidArchive }
                let old = try JSONDecoder().decode(Connection.self, from: blob.data), next = try JSONDecoder().decode(Connection.self, from: actual.data)
                guard old.managerID == next.managerID, old.worldID == next.worldID, old.seed == next.seed,
                      old.phase != .connected || next.phase == .connected else { throw ManagerBackupError.invalidArchive }
            }
            if let blob = entry.world {
                guard let actual = now.world else { throw ManagerBackupError.invalidArchive }
                let old = try JSONDecoder().decode(ManagerWorld.self, from: blob.data)
                var next = try JSONDecoder().decode(ManagerWorld.self, from: actual.data)
                guard let profile = after.first(where: { $0.id == entry.id }) else { throw ManagerBackupError.invalidArchive }
                // Verify the archived season at the restore point, not the newer active manager's club.
                while next.seasonYear > old.seasonYear {
                    guard let bridge = next.seasonRollover else { throw ManagerBackupError.invalidArchive }
                    next = try bridge.previousWorld(for: profile)
                }
                guard old.id == next.id, old.managerID == next.managerID, old.seed == next.seed, old.rules == next.rules,
                      old.generationVersion == next.generationVersion, old.fixtures == next.fixtures,
                      old.controlledClubID == next.controlledClubID, old.appointments == next.appointments,
                      Array((next.jobs?.receipts ?? []).prefix(old.jobs?.receipts.count ?? 0)) == (old.jobs?.receipts ?? []),
                      next.revision >= old.revision, next.gameDate >= old.gameDate,
                      old.players.count <= next.players.count,
                      zip(old.players, next.players).allSatisfy({ $0.hasSameIdentity(as: $1) && $0.teamID == $1.teamID }) else {
                    throw ManagerBackupError.invalidArchive
                }
                guard ManagerBattingSideTransition.permits(from: old, to: next, singleCommand: false) else {
                    throw ManagerBackupError.invalidArchive
                }
                if let setups = old.preparation?.tacticsSetups {
                    guard Array((next.preparation?.tacticsSetups ?? []).prefix(setups.count)) == setups else {
                        throw ManagerBackupError.invalidArchive
                    }
                }
                if let play = old.play {
                    guard let updated = next.play, Array(updated.receipts.prefix(play.receipts.count)) == play.receipts else { throw ManagerBackupError.invalidArchive }
                    for match in play.matches {
                        guard let updatedMatch = updated.match(fixtureID: match.game.fixture.id),
                              updatedMatch.game.home == match.game.home, updatedMatch.game.away == match.game.away,
                              updatedMatch.game.seed == match.game.seed, updatedMatch.game.rules == match.game.rules,
                              updatedMatch.clubAIDecisions == match.clubAIDecisions,
                              updatedMatch.game.pitching?.managedTeamID == match.game.pitching?.managedTeamID,
                              (updatedMatch.game.pitching == nil) == (match.game.pitching == nil),
                              Array((updatedMatch.game.pitching?.changes ?? []).prefix(match.game.pitching?.changes.count ?? 0)) == (match.game.pitching?.changes ?? []),
                              Array(updatedMatch.game.events.prefix(match.game.events.count)) == match.game.events,
                              !match.game.complete || updatedMatch.game == match.game else { throw ManagerBackupError.invalidArchive }
                        if let tactics = match.game.tactics {
                            guard updatedMatch.game.tactics?.preservesPrefix(of: tactics) == true else { throw ManagerBackupError.invalidArchive }
                        } else if updatedMatch.game.tactics != nil { throw ManagerBackupError.invalidArchive }
                        if let changes = match.game.battingChanges {
                            guard updatedMatch.game.battingChanges?.preservesPrefix(of: changes) == true else { throw ManagerBackupError.invalidArchive }
                        } else if updatedMatch.game.battingChanges != nil { throw ManagerBackupError.invalidArchive }
                    }
                }
                if let training = old.training {
                    guard let updated = next.training, updated.preservesPrefix(of: training) else {
                        throw ManagerBackupError.invalidArchive
                    }
                }
            }
        }
    }

    private func recoveryPointer(_ journal: ManagerRecoveryJournal) -> Pointer {
        Pointer(version: 1, generationID: journal.operationID, operationID: journal.operationID,
            archiveDigest: journal.archiveDigest, sourceFingerprint: journal.catalogFingerprint,
            previousBackupID: journal.operationID, previousWasValid: false)
    }

    private func ownsRecoveryProfilePath(_ path: String) -> Bool {
        guard URL(fileURLWithPath: path).standardizedFileURL.path == path else { return false }
        if path == base.path { return true }
        let prefix = base.path + Self.generationSuffix + "/"
        guard path.hasPrefix(prefix) else { return false }
        let parts = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1] == "profiles-v1.json", let id = UUID(uuidString: String(parts[0])) else { return false }
        return String(parts[0]) == id.uuidString
    }

    private func readPreserved(_ id: UUID) throws -> Preserved {
        guard let blob = try Self.readBlob(preservedURL(id), limit: Self.maximumArchiveBytes * 2) else { throw ManagerBackupError.noUndo }
        let value = try JSONDecoder().decode(Preserved.self, from: blob.data)
        guard value.version == 1, value.operationID == id, try fingerprint(value.raw) == value.fingerprint else {
            throw ManagerBackupError.invalidWorkspace
        }
        try verifyRaw(value.raw)
        return value
    }

    private func capture() throws -> ManagerBackupRawWorkspace {
        let profile = try Self.selectedProfileURL(for: base, requireProfile: false)
        let pointer = try Self.readBlob(Self.pointerURL(base), limit: 4_096)
        let seal = try Self.readBlob(Self.sealURL(base), limit: 4_096)
        return try capture(profile: profile, pointer: pointer, seal: seal)
    }
    private func capture(profile: URL, pointer: ManagerBackupBlob?, seal: ManagerBackupBlob? = nil) throws -> ManagerBackupRawWorkspace {
        let value = ManagerBackupRawWorkspace(profiles: try Self.readBlob(profile, limit: Self.maximumItemBytes),
            worlds: try files(in: profile.appendingPathExtension("worlds-v1")),
            connections: try files(in: profile.appendingPathExtension("connections-v1")), pointer: pointer, seal: seal,
            activeProfilePath: profile.path)
        try verifyRaw(value)
        return value
    }
    private func files(in directory: URL) throws -> [ManagerBackupRawFile] {
        try Self.rejectSymlinks(directory)
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        guard children.count <= 64 else { throw ManagerBackupError.invalidWorkspace }
        var result: [ManagerBackupRawFile] = []
        for file in children {
            if file.lastPathComponent == ".DS_Store" { continue }
            guard file.pathExtension == "json", let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  file.lastPathComponent == id.uuidString + ".json",
                  let blob = try Self.readBlob(file, limit: Self.maximumItemBytes) else { throw ManagerBackupError.invalidWorkspace }
            result.append(ManagerBackupRawFile(id: id, blob: blob))
        }
        return result.sorted { $0.id.uuidString < $1.id.uuidString }
    }
    private func verifyRaw(_ raw: ManagerBackupRawWorkspace) throws {
        let blobs = (raw.profiles.map { [$0] } ?? []) + raw.worlds.map(\.blob) + raw.connections.map(\.blob)
        guard Set(raw.worlds.map(\.id)).count == raw.worlds.count, Set(raw.connections.map(\.id)).count == raw.connections.count,
              blobs.allSatisfy({ $0.data.count <= Self.maximumItemBytes && Self.hash($0.data) == $0.sha256 }),
              blobs.reduce(0, { $0 + $1.data.count }) <= Self.maximumRawBytes else { throw ManagerBackupError.invalidArchive }
        if let pointer = raw.pointer { guard pointer.data.count <= 4_096, Self.hash(pointer.data) == pointer.sha256 else { throw ManagerBackupError.invalidArchive } }
        if let seal = raw.seal { guard seal.data.count <= 4_096, Self.hash(seal.data) == seal.sha256 else { throw ManagerBackupError.invalidArchive } }
    }
    private func fingerprint(_ raw: ManagerBackupRawWorkspace) throws -> String { Self.hash(try Self.encode(raw)) }
    private func archive(from raw: ManagerBackupRawWorkspace) throws -> ManagerBackupArchive {
        try verifyRaw(raw)
        guard let profiles = raw.profiles else { throw ManagerBackupError.invalidWorkspace }
        let worlds = Dictionary(uniqueKeysWithValues: raw.worlds.map { ($0.id, $0.blob) })
        let connections = Dictionary(uniqueKeysWithValues: raw.connections.map { ($0.id, $0.blob) })
        let ids = Set(worlds.keys).union(connections.keys)
        let profileIDs = try profileIDs(in: profiles.data)
        guard ids.isSubset(of: Set(profileIDs)) else { throw ManagerBackupError.invalidWorkspace }
        let entries = profileIDs.sorted { $0.uuidString < $1.uuidString }.map { ManagerBackupEntry(id: $0, world: worlds[$0], connection: connections[$0]) }
        let content = Content(version: 1, profiles: profiles, entries: entries)
        return ManagerBackupArchive(version: 1, profiles: profiles, entries: entries, digest: Self.hash(try Self.encode(content)))
    }
    private func profileIDs(in data: Data) throws -> [UUID] {
        struct Profiles: Decodable { let version: Int; let careers: [ManagerCareer] }
        let file = try JSONDecoder().decode(Profiles.self, from: data)
        guard file.version == 1, file.careers.count <= ManagerCareerStore.capacity,
              Set(file.careers.map(\.id)).count == file.careers.count else { throw ManagerBackupError.invalidArchive }
        return file.careers.map(\.id)
    }

    private func validate(_ archive: ManagerBackupArchive) throws -> [ManagerBackupCareerSummary] {
        let blobs = [archive.profiles] + archive.entries.flatMap { [$0.world, $0.connection].compactMap { $0 } }
        guard archive.version == 1, archive.entries.count <= 2, Set(archive.entries.map(\.id)).count == archive.entries.count,
              blobs.allSatisfy({ $0.data.count <= Self.maximumItemBytes && Self.hash($0.data) == $0.sha256 }),
              blobs.reduce(0, { $0 + $1.data.count }) <= Self.maximumRawBytes,
              archive.digest == Self.hash(try Self.encode(Content(version: archive.version, profiles: archive.profiles, entries: archive.entries))) else {
            throw ManagerBackupError.invalidArchive
        }
        let temporary = Self.normalized(FileManager.default.temporaryDirectory).appendingPathComponent("manager-backup-validation-" + UUID().uuidString, isDirectory: true)
        try createOwnedDirectory(temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let profile = temporary.appendingPathComponent("profiles-v1.json")
        try stage(archive, at: profile, injected: false)
        let careers = try ManagerCareerStore(url: profile, checkWorkspace: false).load()
        guard Set(careers.map(\.id)) == Set(archive.entries.map(\.id)) else { throw ManagerBackupError.invalidArchive }
        let worlds = ManagerWorldStore(profileURL: profile, checkWorkspace: false)
        var claimedWorldOwners: [UUID: UUID] = [:]
        return try careers.map { career in
            guard let entry = archive.entries.first(where: { $0.id == career.id }) else { throw ManagerBackupError.invalidArchive }
            let world = try worlds.load(for: career)
            if let world {
                guard claimedWorldOwners[world.id] == nil || claimedWorldOwners[world.id] == career.id else { throw ManagerBackupError.invalidArchive }
                claimedWorldOwners[world.id] = career.id
            }
            let state: ManagerBackupConnectionState
            if let blob = entry.connection {
                let connection = try JSONDecoder().decode(Connection.self, from: blob.data)
                guard connection.version == 1, connection.managerID == career.id else { throw ManagerBackupError.invalidArchive }
                guard claimedWorldOwners[connection.worldID] == nil || claimedWorldOwners[connection.worldID] == career.id else { throw ManagerBackupError.invalidArchive }
                claimedWorldOwners[connection.worldID] = career.id
                if connection.phase == .initializing {
                    let expected = try ManagerWorldGeneration.make(for: career)
                    guard connection.worldID == expected.id, connection.seed == expected.seed,
                          world == nil || world == expected else { throw ManagerBackupError.invalidArchive }
                    state = .initializing
                } else {
                    guard world != nil else { throw ManagerBackupError.invalidArchive }
                    state = .connected
                }
            } else if world != nil { state = .legacyWorld }
            else {
                guard career.gameDate == career.startDate else { throw ManagerBackupError.invalidArchive }
                state = .unconnected
            }
            let active = world?.play?.activeMatch?.game
            return ManagerBackupCareerSummary(id: career.id, name: career.name, teamID: world?.controlledClubID ?? career.teamID,
                gameDate: world?.gameDate ?? career.gameDate, connectionState: state,
                activeMatchFixtureID: active?.fixture.id,
                activeMatchSummary: active.map { ManagerBackupActiveMatchSummary(half: $0.half, awayScore: $0.awayScore, homeScore: $0.homeScore) },
                completedMatchCount: world?.play?.completedFixtureIDs().count ?? 0, worldRevision: world?.revision)
        }
    }

    private func stage(_ archive: ManagerBackupArchive, at profile: URL, injected: Bool) throws {
        try createOwnedDirectory(profile.deletingLastPathComponent())
        func store(_ blob: ManagerBackupBlob, at url: URL) throws {
            try createOwnedDirectory(url.deletingLastPathComponent())
            if injected { try writeOnce(blob.data, to: url) }
            else { try Self.rejectSymlinks(url); try blob.data.write(to: url, options: .atomic) }
        }
        try store(archive.profiles, at: profile)
        for entry in archive.entries {
            if let world = entry.world { try store(world, at: profile.appendingPathExtension("worlds-v1").appendingPathComponent(entry.id.uuidString + ".json")) }
            if let connection = entry.connection { try store(connection, at: profile.appendingPathExtension("connections-v1").appendingPathComponent(entry.id.uuidString + ".json")) }
        }
    }
    private func writeOnce(_ data: Data, to url: URL) throws {
        try Self.rejectSymlinks(url)
        if let existing = try Self.readBlob(url, limit: Self.maximumArchiveBytes * 2) {
            guard existing.data == data else { throw ManagerBackupError.staleCandidate }
        } else { try write(data, url) }
    }
    private func createOwnedDirectory(_ url: URL) throws {
        try Self.rejectSymlinks(url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private static func pointerURL(_ base: URL) -> URL { base.appendingPathExtension("active-v1.json") }
    private static func sealURL(_ base: URL) -> URL { base.appendingPathExtension("activation-v1.json") }
    private static func seal(for base: URL) throws -> Seal? {
        guard let blob = try readBlob(sealURL(base), limit: 4_096) else { return nil }
        let value = try JSONDecoder().decode(Seal.self, from: blob.data)
        guard value.version == 1, validHash(value.sourceFingerprint) else { throw ManagerBackupError.invalidWorkspace }
        return value
    }
    private func removeUncommittedSeal(_ candidate: ManagerBackupCandidate) throws {
        guard try Self.pointer(for: base) == nil, let seal = try Self.seal(for: base),
              seal.phase == .prepared, seal.operationID == candidate.operationID, seal.sourceFingerprint == candidate.currentFingerprint else {
            throw ManagerBackupError.operationFailed
        }
        try Self.rejectSymlinks(Self.sealURL(base))
        try FileManager.default.removeItem(at: Self.sealURL(base))
    }
    private func resumeOwnUncommittedSeal(_ candidate: ManagerBackupCandidate) throws {
        guard try Self.pointer(for: base) == nil, let seal = try Self.seal(for: base) else { return }
        guard seal.phase == .prepared, seal.operationID == candidate.operationID, seal.sourceFingerprint == candidate.currentFingerprint,
              candidate.source.pointer == nil, candidate.source.seal == nil,
              candidate.source.activeProfilePath == base.path else { throw ManagerBackupError.staleCandidate }
        let legacy = try capture(profile: base, pointer: nil, seal: nil)
        guard try fingerprint(legacy) == candidate.currentFingerprint else { throw ManagerBackupError.staleCandidate }
        try removeUncommittedSeal(candidate)
    }
    private func acknowledgeActivation(_ candidate: ManagerBackupCandidate) throws {
        try finishActivation(operationID: candidate.operationID, sourceFingerprint: candidate.currentFingerprint)
    }
    private func recoverPreviousActivationIfNeeded(for candidate: ManagerBackupCandidate) throws {
        guard let pointer = try Self.pointer(for: base), let seal = try Self.seal(for: base), seal.phase == .prepared else { return }
        guard pointer.operationID == seal.operationID, pointer.sourceFingerprint == seal.sourceFingerprint else {
            throw ManagerBackupError.invalidWorkspace
        }
        let expected = Intent(version: 1, operationID: pointer.operationID,
            archiveDigest: pointer.archiveDigest, sourceFingerprint: pointer.sourceFingerprint)
        let manifest = generationFolder(pointer.generationID).appendingPathComponent("intent.json")
        guard let blob = try Self.readBlob(manifest, limit: 4_096),
              try JSONDecoder().decode(Intent.self, from: blob.data) == expected else { throw ManagerBackupError.invalidWorkspace }
        let current = try capture()
        guard try fingerprint(current) == candidate.currentFingerprint else { throw ManagerBackupError.staleCandidate }
        _ = try validate(archive(from: current))
        guard try fingerprint(capture()) == candidate.currentFingerprint else { throw ManagerBackupError.staleCandidate }
        try finishActivation(operationID: pointer.operationID, sourceFingerprint: pointer.sourceFingerprint)
        // The incoming preview included the prepared seal. Reconfirm against the acknowledged source.
        throw ManagerBackupError.staleCandidate
    }
    private func finishActivation(operationID: UUID, sourceFingerprint: String) throws {
        guard let seal = try Self.seal(for: base) else { throw ManagerBackupError.operationFailed }
        if seal.phase == .activated { return }
        guard seal.operationID == operationID, seal.sourceFingerprint == sourceFingerprint else {
            throw ManagerBackupError.operationFailed
        }
        let bytes = try Self.encode(Seal(version: 1, operationID: seal.operationID,
            sourceFingerprint: seal.sourceFingerprint, phase: .activated))
        do { try write(bytes, Self.sealURL(base)) }
        catch {
            guard let observed = try? Self.readBlob(Self.sealURL(base), limit: 4_096), observed.data == bytes else {
                throw ManagerBackupError.operationFailed
            }
        }
    }
    private static func generationProfile(base: URL, id: UUID) -> URL {
        URL(fileURLWithPath: base.path + generationSuffix, isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent("profiles-v1.json")
    }
    private static func pointer(for base: URL) throws -> Pointer? {
        guard let blob = try readBlob(pointerURL(base), limit: 4_096) else { return nil }
        let value = try JSONDecoder().decode(Pointer.self, from: blob.data)
        guard value.version == 1, value.generationID == value.operationID, value.previousBackupID == value.operationID,
              validHash(value.archiveDigest), validHash(value.sourceFingerprint) else { throw ManagerBackupError.invalidWorkspace }
        return value
    }
    private static func baseURL(for profile: URL) throws -> URL {
        let parent = profile.deletingLastPathComponent(), root = parent.deletingLastPathComponent()
        if root.lastPathComponent.hasSuffix(generationSuffix) {
            guard profile.lastPathComponent == "profiles-v1.json", UUID(uuidString: parent.lastPathComponent) != nil else { throw ManagerBackupError.invalidWorkspace }
            let name = String(root.lastPathComponent.dropLast(generationSuffix.count))
            return try checkedBase(root.deletingLastPathComponent().appendingPathComponent(name))
        }
        guard !profile.pathComponents.contains(where: { $0.hasSuffix(generationSuffix) }) else { throw ManagerBackupError.invalidWorkspace }
        return try checkedBase(profile)
    }
    private static func checkedBase(_ url: URL) throws -> URL {
        let url = normalized(url)
        guard url.isFileURL, url.pathExtension == "json", !url.lastPathComponent.hasSuffix(".active-v1.json"),
              !url.pathComponents.contains(where: { $0.hasSuffix(generationSuffix) }) else { throw ManagerBackupError.invalidWorkspace }
        try rejectSymlinks(url)
        return url
    }
    private static func normalized(_ url: URL) -> URL {
        guard url.isFileURL else { return url }
        let path = url.standardizedFileURL.path
        // Platform aliases are trusted prefixes; user-created links below them still fail closed.
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { return URL(fileURLWithPath: "/private" + path) }
        return URL(fileURLWithPath: path)
    }
    private static func rejectSymlinks(_ url: URL) throws {
        guard url.isFileURL else { throw ManagerBackupError.invalidWorkspace }
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for component in normalized(url).pathComponents.dropFirst() {
            current.appendPathComponent(component)
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: current.path)
                guard attributes[.type] as? FileAttributeType != .typeSymbolicLink else { throw ManagerBackupError.invalidWorkspace }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile { break }
        }
    }
    private static func readBlob(_ url: URL, limit: Int) throws -> ManagerBackupBlob? {
        try rejectSymlinks(url)
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: url.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.int64Value >= 0, size.int64Value <= limit else { throw ManagerBackupError.invalidWorkspace }
        let data = try Data(contentsOf: url)
        guard data.count <= limit else { throw ManagerBackupError.invalidWorkspace }
        return ManagerBackupBlob(data: data, sha256: hash(data))
    }
    private static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    private static func validHash(_ value: String) -> Bool { value.count == 64 && value.allSatisfy { "0123456789abcdef".contains($0) } }
    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(value)
    }
    private func strictArchiveShape(_ data: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == ["version", "profiles", "entries", "digest"],
              let profiles = object["profiles"] as? [String: Any], Set(profiles.keys) == ["data", "sha256"],
              let entries = object["entries"] as? [[String: Any]], entries.count <= 2 else { throw ManagerBackupError.invalidArchive }
        for entry in entries {
            guard Set(entry.keys).isSubset(of: ["id", "world", "connection"]), entry["id"] is String else { throw ManagerBackupError.invalidArchive }
            for key in ["world", "connection"] where entry[key] != nil {
                guard let blob = entry[key] as? [String: Any], Set(blob.keys) == ["data", "sha256"] else { throw ManagerBackupError.invalidArchive }
            }
        }
    }
}
