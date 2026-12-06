import Foundation

/// Manager profiles have their own versioned file; player V15 stores and backups are never opened here.
struct ManagerCareer: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let teamID: String
    let leagueID: String
    let startDate: String
    var gameDate: String
}

struct ManagerDraft: Equatable {
    let id: UUID
    var name = ""
    var teamID = ""

    init(id: UUID = UUID()) { self.id = id }
}

enum ManagerCareerError: LocalizedError {
    case invalidName, invalidClub, capacity, invalidFile, conflictingCommand

    var errorDescription: String? {
        switch self {
        case .invalidName: "감독 이름은 공백을 제외한 1~12자로 입력해 주세요."
        case .invalidClub: "국내 1군 구단을 선택해 주세요."
        case .capacity: "감독 커리어는 최대 2개입니다. 기존 감독을 선택해 계속할 수 있습니다."
        case .invalidFile: "감독 저장 자료를 확인할 수 없습니다. 기존 파일은 변경하지 않았습니다."
        case .conflictingCommand: "이미 확정된 생성 내용과 다릅니다. 감독 명단을 다시 확인해 주세요."
        }
    }
}

@MainActor final class ManagerCareerStore {
    static let capacity = 2
    static let initialDate = "2026-04-01"
    static var teamIDs: [String] { CareerTeamDirectory.expandedDomesticFirstIDs }
    typealias Write = (Data, URL) throws -> Void

    private struct File: Codable {
        let version: Int
        var careers: [ManagerCareer]
    }

    let url: URL
    private let write: Write
    private let checkWorkspace: Bool

    init(url: URL, write: @escaping Write = { try $0.write(to: $1, options: .atomic) }, checkWorkspace: Bool = true) {
        self.url = url
        self.write = write
        self.checkWorkspace = checkWorkspace
    }

    static func defaultURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
            .appendingPathComponent("ManagerCareers", isDirectory: true).appendingPathComponent("profiles-v1.json")
    }

    static func validate(_ draft: ManagerDraft) throws {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 12, !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ManagerCareerError.invalidName
        }
        guard teamIDs.contains(draft.teamID) else { throw ManagerCareerError.invalidClub }
    }

    func load() throws -> [ManagerCareer] {
        if checkWorkspace { try ManagerBackupStore.assertActiveProfile(url) }
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
        let file: File
        do { file = try JSONDecoder().decode(File.self, from: data) }
        catch { throw ManagerCareerError.invalidFile }
        guard file.version == 1, file.careers.count <= Self.capacity,
              Set(file.careers.map(\.id)).count == file.careers.count else { throw ManagerCareerError.invalidFile }
        for career in file.careers {
            var draft = ManagerDraft(id: career.id); draft.name = career.name; draft.teamID = career.teamID
            do {
                try Self.validate(draft)
                _ = try GameDate(career.gameDate)
            } catch { throw ManagerCareerError.invalidFile }
            guard career.name == career.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  career.leagueID == "domestic-first", career.startDate == Self.initialDate,
                  career.gameDate >= career.startDate else { throw ManagerCareerError.invalidFile }
        }
        return file.careers
    }

    @discardableResult func create(_ draft: ManagerDraft) throws -> ManagerCareer {
        try Self.validate(draft)
        var careers = try load()
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // A form owns one command ID through failure, retry and repeated confirmation.
        if let existing = careers.first(where: { $0.id == draft.id }) {
            guard existing.name == name, existing.teamID == draft.teamID else { throw ManagerCareerError.conflictingCommand }
            return existing
        }
        guard careers.count < Self.capacity else { throw ManagerCareerError.capacity }
        let career = ManagerCareer(id: draft.id, name: name, teamID: draft.teamID, leagueID: "domestic-first",
                                   startDate: Self.initialDate, gameDate: Self.initialDate)
        careers.append(career)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(File(version: 1, careers: careers))
        if checkWorkspace { try ManagerBackupStore.assertActiveProfile(url) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try write(data, url)
        return career
    }
}
