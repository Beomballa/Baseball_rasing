import Foundation
import CryptoKit

enum ManagerBackupConnectionState: String, Equatable { case unconnected, initializing, connected, legacyWorld }

struct ManagerBackupCareerSummary: Equatable {
    let id: UUID
    let name: String
    let teamID: String
    let gameDate: String
    let connectionState: ManagerBackupConnectionState
    let activeMatchFixtureID: UUID?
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
            guard try seal(for: base) != nil else { throw ManagerBackupError.invalidWorkspace }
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
    private func previewFolder(_ id: UUID) -> URL { previewRoot.appendingPathComponent(id.uuidString, isDirectory: true) }
    private func generationFolder(_ id: UUID) -> URL { Self.generationProfile(base: base, id: id).deletingLastPathComponent() }
    private func preservedURL(_ id: UUID) -> URL { preservedRoot.appendingPathComponent(id.uuidString + ".json") }

    private func readPreserved(_ id: UUID) throws -> Preserved {
        guard let blob = try Self.readBlob(preservedURL(id), limit: Self.maximumArchiveBytes * 2) else { throw ManagerBackupError.noUndo }
        let value = try JSONDecoder().decode(Preserved.self, from: blob.data)
        guard value.version == 1, value.operationID == id, try fingerprint(value.raw) == value.fingerprint else {
            throw ManagerBackupError.invalidWorkspace
        }
        guard try Self.baseURL(for: URL(fileURLWithPath: value.raw.activeProfilePath)) == base else { throw ManagerBackupError.invalidWorkspace }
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
            return ManagerBackupCareerSummary(id: career.id, name: career.name, teamID: career.teamID,
                gameDate: world?.gameDate ?? career.gameDate, connectionState: state,
                activeMatchFixtureID: world?.play?.activeMatch?.game.fixture.id,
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
