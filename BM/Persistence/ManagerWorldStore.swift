import Foundation

@MainActor final class ManagerWorldStore {
    typealias Write = (Data, URL) throws -> Void
    let directory: URL
    let connectionDirectory: URL
    private let write: Write
    private let connectionWrite: Write
    private let profileURL: URL
    private let checkWorkspace: Bool

    private struct Connection: Codable, Equatable {
        enum Phase: String, Codable { case initializing, connected }
        let version: Int
        let managerID: UUID
        let worldID: UUID
        let seed: UInt64
        let phase: Phase
    }

    init(profileURL: URL, write: @escaping Write = { try $0.write(to: $1, options: .atomic) },
         connectionWrite: @escaping Write = { try $0.write(to: $1, options: .atomic) }, checkWorkspace: Bool = true) {
        directory = profileURL.appendingPathExtension("worlds-v1")
        connectionDirectory = profileURL.appendingPathExtension("connections-v1")
        self.write = write
        self.connectionWrite = connectionWrite
        self.profileURL = profileURL
        self.checkWorkspace = checkWorkspace
    }

    func url(for managerID: UUID) -> URL { directory.appendingPathComponent(managerID.uuidString + ".json") }
    func connectionURL(for managerID: UUID) -> URL { connectionDirectory.appendingPathComponent(managerID.uuidString + ".json") }

    func load(for career: ManagerCareer) throws -> ManagerWorld? {
        if checkWorkspace { try ManagerBackupStore.assertActiveProfile(profileURL) }
        let connection = try readConnection(for: career)
        let data: Data
        do { data = try Data(contentsOf: url(for: career.id)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            if connection?.phase == .connected { throw ManagerWorldError.missingWorld }
            return nil
        }
        let world: ManagerWorld
        do {
            world = try JSONDecoder().decode(ManagerWorld.self, from: data)
            try world.validate(for: career)
            if let connection {
                guard connection.worldID == world.id, connection.seed == world.seed,
                      connection.phase == .connected || (world.revision == 0 && world.preparation == nil && world.play == nil && world.training == nil) else {
                    throw ManagerWorldError.invalidFile
                }
            } else if world.preparation != nil || world.play != nil || world.training != nil {
                throw ManagerWorldError.invalidFile
            }
        } catch { throw ManagerWorldError.invalidFile }
        return world
    }

    /// Explicit Continue establishes connection proof; an existing world aggregate is never rewritten by open.
    func open(for career: ManagerCareer) throws -> ManagerWorld {
        if let world = try load(for: career) {
            try connect(world, for: career)
            return world
        }
        let world = try ManagerWorldGeneration.make(for: career)
        if let connection = try readConnection(for: career) {
            guard connection.phase == .initializing, connection.worldID == world.id, connection.seed == world.seed else {
                throw ManagerWorldError.invalidFile
            }
        } else {
            try saveConnection(world, for: career, phase: .initializing)
        }
        try persist(world, for: career)
        try connect(world, for: career)
        return world
    }

    /// Foundation for later commands; current home/menu reads never call commit.
    func commit(_ world: ManagerWorld, for career: ManagerCareer, expectedRevision: Int) throws {
        guard let current = try load(for: career) else { throw ManagerWorldError.missingWorld }
        guard expectedRevision >= 0, expectedRevision < Int.max,
              current.revision == expectedRevision, world.revision == expectedRevision + 1,
              current.id == world.id, current.seed == world.seed, current.rules == world.rules,
              current.generationVersion == world.generationVersion,
              Set(current.players.map(\.id)) == Set(world.players.map(\.id)),
              current.players.allSatisfy({ original in
                  world.players.first(where: { $0.id == original.id }).map { original.hasSameIdentity(as: $0) } == true
              }),
              current.fixtures == world.fixtures, world.gameDate >= current.gameDate else { throw ManagerWorldError.conflict }
        if let training = current.training {
            guard let updated = world.training,
                  updated.version == training.version,
                  updated.adoptedAt == training.adoptedAt,
                  updated.adoptedRevision == training.adoptedRevision,
                  updated.initialPlayers == training.initialPlayers,
                  Array(updated.receipts.prefix(training.receipts.count)) == training.receipts,
                  Array(updated.days.prefix(training.days.count)) == training.days else { throw ManagerWorldError.conflict }
        }
        try world.validate(for: career)
        try connect(current, for: career)
        try persist(world, for: career)
    }

    private func readConnection(for career: ManagerCareer) throws -> Connection? {
        let data: Data
        do { data = try Data(contentsOf: connectionURL(for: career.id)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        do {
            let connection = try JSONDecoder().decode(Connection.self, from: data)
            guard connection.version == 1, connection.managerID == career.id else { throw ManagerWorldError.invalidFile }
            return connection
        } catch { throw ManagerWorldError.invalidFile }
    }

    private func connect(_ world: ManagerWorld, for career: ManagerCareer) throws {
        if let connection = try readConnection(for: career), connection.phase == .connected { return }
        try saveConnection(world, for: career, phase: .connected)
    }

    private func saveConnection(_ world: ManagerWorld, for career: ManagerCareer, phase: Connection.Phase) throws {
        if checkWorkspace { try ManagerBackupStore.assertActiveProfile(profileURL) }
        let connection = Connection(version: 1, managerID: career.id, worldID: world.id, seed: world.seed, phase: phase)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(connection)
        try FileManager.default.createDirectory(at: connectionDirectory, withIntermediateDirectories: true)
        try connectionWrite(data, connectionURL(for: career.id))
    }

    private func persist(_ world: ManagerWorld, for career: ManagerCareer) throws {
        if checkWorkspace { try ManagerBackupStore.assertActiveProfile(profileURL) }
        try world.validate(for: career)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(world)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try write(data, url(for: career.id))
    }
}
